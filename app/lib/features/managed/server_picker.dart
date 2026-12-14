import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:shared_preferences/shared_preferences.dart';

import '../../data/api/models.dart';

/// Умный выбор сервера («ИИ-выбор»).
///
/// Как работает:
/// 1. Замер: сколько отвечает каждый живой сервер ([ServerProbe]).
/// 2. Обучение: время ответа сглаживается (скользящее среднее), сбои дают
///    штраф, который со временем забывается. Так один случайный медленный
///    замер не портит оценку, а сервер, который часто падает, опускается вниз.
/// 3. Оценка: время ответа × загрузка сервера + штраф за сбои. Меньше — лучше.
/// 4. Переключение: только если новый сервер лучше текущего хотя бы на
///    [switchMargin] и это подтвердилось [confirmations] проверки подряд.
///    Иначе приложение прыгало бы между серверами туда-сюда.
///
/// Что запоминается: только id сервера и его оценка. Ни имени сети,
/// ни IP-адресов, ни посещённых сайтов (раздел 1.9 ТЗ).
class ServerPicker {
  ServerPicker({
    required this.probe,
    this.prefs,
    this.smoothing = 0.4,
    this.switchMargin = 0.2,
    this.confirmations = 2,
  }) {
    _restore();
  }

  final ServerProbe probe;
  final SharedPreferences? prefs;

  /// Вес нового замера в скользящем среднем (0…1).
  final double smoothing;

  /// Насколько новый сервер должен быть лучше: 0.2 = на 20%.
  final double switchMargin;

  /// Сколько проверок подряд он должен быть лучше.
  final int confirmations;

  static const kPrefs = 'ot.picker.stats';

  /// Время ответа, если замеров ещё нет.
  static const _unknownMs = 150.0;

  /// Штраф за один сбой в миллисекундах «оценки».
  static const _failCostMs = 300.0;

  /// Как быстро забываются сбои: штраф × это число на каждую проверку.
  static const _forget = 0.7;

  final Map<String, ServerStats> _stats = {};
  String? _streakFor;
  int _streak = 0;

  ServerStats statsFor(String id) => _stats.putIfAbsent(id, ServerStats.new);

  /// Замеряет все живые серверы и ранжирует их. null — живых нет.
  Future<PickResult?> evaluate(List<NodeInfo> nodes) async {
    final alive = nodes.where((n) => n.alive).toList();
    if (alive.isEmpty) return null;

    final rtts = await Future.wait(alive.map(_safeMeasure));
    for (var i = 0; i < alive.length; i++) {
      final s = statsFor(alive[i].id);
      s.failPenalty *= _forget;
      final rtt = rtts[i];
      if (rtt == null) {
        // Сервер не ответил на замер: это сбой, только если замер был возможен.
        if (probe.canMeasure(alive[i])) s.failPenalty += 1;
      } else {
        final ms = rtt.inMicroseconds / 1000;
        s.latencyMs =
            s.latencyMs == null ? ms : s.latencyMs! * (1 - smoothing) + ms * smoothing;
        s.samples++;
      }
    }

    final scores = {for (final n in alive) n.id: score(n)};
    final ranked = [...alive]..sort((a, b) => scores[a.id]!.compareTo(scores[b.id]!));
    _save();
    return PickResult(
      best: ranked.first,
      ranked: ranked,
      scores: scores,
      reason: _reason(ranked),
    );
  }

  /// Оценка сервера. Меньше — лучше.
  double score(NodeInfo n) {
    final s = statsFor(n.id);
    final latency = s.latencyMs ?? _unknownMs;
    final load = (n.load ?? 0).clamp(0.0, 1.0);
    return latency * (1 + 1.5 * load) + _failCostMs * s.failPenalty;
  }

  /// Переключаться ли с [currentId] на лучший из [r].
  bool shouldSwitch(String currentId, PickResult r) {
    final current = r.ranked.where((n) => n.id == currentId).firstOrNull;
    if (current == null) {
      // Текущий сервер пропал из живых — уходим сразу.
      _resetStreak();
      return r.best.id != currentId;
    }
    if (r.best.id == currentId) {
      _resetStreak();
      return false;
    }
    final better = r.scores[r.best.id]! <= r.scores[currentId]! * (1 - switchMargin);
    if (!better) {
      _resetStreak();
      return false;
    }
    if (_streakFor == r.best.id) {
      _streak++;
    } else {
      _streakFor = r.best.id;
      _streak = 1;
    }
    if (_streak >= confirmations) {
      _resetStreak();
      return true;
    }
    return false;
  }

  /// Подключение к серверу не удалось — опускаем его в рейтинге.
  void recordFailure(String id) {
    statsFor(id).failPenalty += 1;
    _save();
  }

  void _resetStreak() {
    _streakFor = null;
    _streak = 0;
  }

  PickReason _reason(List<NodeInfo> ranked) {
    if (ranked.length == 1) return PickReason.onlyOne;
    final best = ranked.first;
    double lat(NodeInfo n) => statsFor(n.id).latencyMs ?? _unknownMs;
    double load(NodeInfo n) => n.load ?? 0;
    final fastest = ranked.every((n) => lat(best) <= lat(n));
    final freest = ranked.every((n) => load(best) <= load(n));
    if (fastest && !freest) return PickReason.fastest;
    if (freest && !fastest) return PickReason.leastLoaded;
    if (fastest && freest) return PickReason.fastest;
    return PickReason.balanced;
  }

  Future<Duration?> _safeMeasure(NodeInfo n) async {
    try {
      return await probe.measure(n);
    } catch (_) {
      return null;
    }
  }

  void _restore() {
    final raw = prefs?.getString(kPrefs);
    if (raw == null) return;
    try {
      final j = jsonDecode(raw) as Map<String, dynamic>;
      j.forEach((id, v) {
        final m = v as Map<String, dynamic>;
        _stats[id] = ServerStats()
          ..latencyMs = (m['ms'] as num?)?.toDouble()
          ..failPenalty = (m['fail'] as num?)?.toDouble() ?? 0
          ..samples = (m['n'] as num?)?.toInt() ?? 0;
      });
    } on Object {
      _stats.clear();
    }
  }

  void _save() {
    final p = prefs;
    if (p == null) return;
    unawaited(p.setString(
      kPrefs,
      jsonEncode({
        for (final e in _stats.entries)
          e.key: {'ms': e.value.latencyMs, 'fail': e.value.failPenalty, 'n': e.value.samples},
      }),
    ));
  }
}

/// Что приложение знает о сервере.
class ServerStats {
  /// Сглаженное время ответа. null — замеров ещё не было.
  double? latencyMs;

  /// Штраф за недавние сбои. Уменьшается с каждой проверкой.
  double failPenalty = 0;
  int samples = 0;
}

enum PickReason { fastest, leastLoaded, balanced, onlyOne }

class PickResult {
  const PickResult({
    required this.best,
    required this.ranked,
    required this.scores,
    required this.reason,
  });

  final NodeInfo best;
  final List<NodeInfo> ranked;
  final Map<String, double> scores;
  final PickReason reason;
}

/// Замер времени ответа сервера.
abstract interface class ServerProbe {
  /// Можно ли замерить этот сервер (например, известен его адрес).
  bool canMeasure(NodeInfo node);

  /// null — сервер не ответил.
  Future<Duration?> measure(NodeInfo node);
}

/// Замер через TCP-подключение к адресу сервера. Ответ «порт закрыт» тоже
/// приходит от самого сервера, поэтому его время — это время пути туда и обратно.
class TcpServerProbe implements ServerProbe {
  const TcpServerProbe({this.timeout = const Duration(seconds: 2)});

  final Duration timeout;

  @override
  bool canMeasure(NodeInfo node) => node.host != null;

  @override
  Future<Duration?> measure(NodeInfo node) async {
    final host = node.host;
    if (host == null) return null;
    final sw = Stopwatch()..start();
    try {
      final socket = await Socket.connect(host, node.port ?? 443, timeout: timeout);
      socket.destroy();
      return sw.elapsed;
    } on SocketException catch (e) {
      // 111 Linux/Android, 61 macOS, 10061 Windows: «соединение отклонено».
      const refused = {111, 61, 10061};
      if (refused.contains(e.osError?.errorCode) && sw.elapsed < timeout) {
        return sw.elapsed;
      }
      return null;
    }
  }
}
