import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

import '../../core/config.dart';
import '../../platform/installation_keys.dart';
import 'models.dart';
import 'omni_api.dart';

/// Клиент бэкенда команды (папка backend/ в репозитории alif-vpn-web).
///
/// Экраны и ManagedController не меняются: этот класс переводит интерфейс
/// [OmniApi] на пути бэкенда. Соответствие (подробно в docs/CONTRACTS.md):
///
/// | OmniApi                 | Бэкенд                                        |
/// |-------------------------|-----------------------------------------------|
/// | registerInstallation    | POST /devices/  → id и device_token           |
/// | getNodes                | GET  /servers/                                |
/// | createTrial / createPeer| POST /sessions/ (WireGuard, ключ с телефона)  |
/// | getCurrentTrial         | GET  /sessions/ + heartbeat активной сессии    |
/// | deletePeer              | DELETE /sessions/{id}/                        |
///
/// В бэкенде нет понятия «пробный доступ на 30 минут». Окно доступа
/// начинается с started_at первой сессии (время сервера), конец —
/// через [kTrialLength]. «Сейчас» берётся из заголовка Date ответа сервера,
/// а не из часов телефона. Одна выдача на установку пока держится здесь,
/// на телефоне; когда в бэкенде появится такая проверка, её надо убрать.
///
/// В журнал ничего не пишется: ни тела, ни токен, ни ключи, ни адреса.
class AlifOmniApi implements OmniApi {
  AlifOmniApi({
    required String base,
    required InstallationKeys keys,
    required SharedPreferences prefs,
    http.Client? client,
    this.timeout = const Duration(seconds: 15),
    this.appVersion = '0.1.0',
  })  : _base = Uri.parse(base.endsWith('/') ? base : '$base/')
            .resolve('api/v1/'),
        _keys = keys,
        _prefs = prefs,
        _client = client ?? http.Client();

  final Uri _base;
  final InstallationKeys _keys;
  final SharedPreferences _prefs;
  final http.Client _client;
  final Duration timeout;
  final String appVersion;

  // Ключи хранения. Токен устройства — секрет: когда Kotlin-часть будет
  // готова, его нужно перенести в Keystore (как ключ установки).
  static const kDeviceIdentifier = 'ot.alif.device_identifier';
  static const kDeviceId = 'ot.alif.device_id';
  static const kDeviceToken = 'ot.alif.device_token';
  static const kTrialStarted = 'ot.alif.trial_started';
  static const kSessionId = 'ot.alif.session_id';
  static const kSessionConfig = 'ot.alif.session_config';

  String? _serverId;
  String? _serverLabel;

  // ------------------------------------------------------------ transport

  Future<({Object? body, DateTime serverTime})> _send(
    String method,
    String path, {
    Map<String, Object?>? body,
    bool auth = true,
    bool allowNotFound = false,
  }) async {
    final uri = _base.resolve(path);
    final encoded = body == null ? null : jsonEncode(body);
    final headers = <String, String>{
      'Accept': 'application/json',
      if (encoded != null) 'Content-Type': 'application/json',
      if (auth) ..._authHeaders(),
    };
    final http.Response res;
    try {
      final req = http.Request(method, uri)..headers.addAll(headers);
      if (encoded != null) req.body = encoded;
      res = await http.Response.fromStream(
          await _client.send(req).timeout(timeout));
    } on SocketException {
      throw const ApiOffline();
    } on http.ClientException {
      throw const ApiOffline();
    } on TimeoutException {
      throw const ApiUnavailable();
    }
    final serverTime = _serverTime(res);
    if (allowNotFound && res.statusCode == 404) {
      return (body: null, serverTime: serverTime);
    }
    if (res.statusCode >= 500) throw const ApiUnavailable();
    if (res.statusCode >= 400) {
      throw ApiRejected(res.statusCode, _errorCode(res));
    }
    final decoded =
        res.bodyBytes.isEmpty ? null : jsonDecode(utf8.decode(res.bodyBytes));
    return (body: decoded, serverTime: serverTime);
  }

  Map<String, String> _authHeaders() {
    final id = _prefs.getString(kDeviceId);
    final token = _prefs.getString(kDeviceToken);
    if (id == null || token == null) return const {};
    return {'X-Device-ID': id, 'X-Device-Token': token};
  }

  /// Время сервера из заголовка Date. Без него — ответ считается неполным.
  DateTime _serverTime(http.Response res) {
    final raw = res.headers['date'];
    if (raw == null) throw const ApiUnavailable();
    try {
      return HttpDate.parse(raw).toUtc();
    } on FormatException {
      throw const ApiUnavailable();
    } on HttpException {
      throw const ApiUnavailable();
    }
  }

  /// Бэкенд отвечает текстом в "detail". Переводим известные отказы в коды,
  /// которые понимает экран. Сам текст на экран не выводится.
  String? _errorCode(http.Response res) {
    try {
      final j = jsonDecode(utf8.decode(res.bodyBytes));
      if (j is! Map) return null;
      if (j['code'] != null) return '${j['code']}';
      final detail = '${j['detail'] ?? ''}'.toLowerCase();
      if (res.statusCode == 403 && detail.contains('реклам')) return 'AD_REQUIRED';
      if (res.statusCode == 403 && detail.contains('premium')) return 'NO_CAPACITY';
      if (res.statusCode == 403 && detail.contains('уже зарегистрировано')) {
        return 'DEVICE_EXISTS';
      }
      return null;
    } on FormatException {
      return null;
    }
  }

  Map<String, Object?> _map(Object? o) => (o as Map).cast<String, Object?>();

  // ------------------------------------------------------------- OmniApi

  @override
  Future<void> registerInstallation({
    required String publicKey,
    required int consentVersion,
  }) async {
    if (_prefs.getString(kDeviceToken) != null) return;
    // Случайный ID установки, не IMEI и не серийный номер.
    final identifier = _prefs.getString(kDeviceIdentifier) ?? _randomId();
    await _prefs.setString(kDeviceIdentifier, identifier);
    final r = await _send('POST', 'devices/', auth: false, body: {
      'device_identifier': identifier,
      'platform': 'android',
      'app_version': appVersion,
    });
    final j = _map(r.body);
    final token = j['device_token'];
    if (token == null) throw const ApiRejected(409, 'DEVICE_EXISTS');
    await _prefs.setString(kDeviceId, '${j['id']}');
    await _prefs.setString(kDeviceToken, '$token');
  }

  @override
  Future<List<NodeInfo>> getNodes() async {
    final r = await _send('GET', 'servers/', auth: false);
    final raw = r.body;
    final list = raw is Map ? raw['results'] : raw;
    final nodes = <NodeInfo>[
      for (final e in (list as List? ?? const []))
        if (_map(e)['is_premium_only'] != true)
          NodeInfo(
            id: '${_map(e)['id']}',
            label: '${_map(e)['city'] ?? _map(e)['name'] ?? _map(e)['id']}',
            alive: _map(e)['status'] == 'active',
            load: (_map(e)['current_load_percent'] as num?) == null
                ? null
                : (_map(e)['current_load_percent']! as num).toDouble() / 100,
            host: _map(e)['endpoint'] as String?,
          ),
    ];
    // Сервер отдаёт список по возрастанию нагрузки: берём первый живой.
    final alive = nodes.where((n) => n.alive);
    _serverId = alive.isEmpty ? null : alive.first.id;
    _serverLabel = alive.isEmpty ? null : alive.first.label;
    return nodes;
  }

  @override
  Future<TrialInfo> createTrial(
      {required String idempotencyKey, String? nodeId}) async {
    final started = _trialStarted();
    if (started != null) {
      // Выдача на эту установку уже была: вторую не просим (как 403 по ТЗ).
      throw const ApiRejected(403, 'TRIAL_EXISTS');
    }
    final r = await _createSession(idempotencyKey, nodeId);
    final startedAt = DateTime.parse('${r.session['started_at']}').toUtc();
    await _prefs.setString(kTrialStarted, startedAt.toIso8601String());
    return _trialAt(startedAt, r.serverTime);
  }

  @override
  Future<PeerInfo> createPeer(
      {required String idempotencyKey, String? nodeId}) async {
    final id = _prefs.getString(kSessionId);
    final cfg = _prefs.getString(kSessionConfig);
    if (id != null && cfg != null) {
      return _peerFrom(id, _map(jsonDecode(cfg)));
    }
    // Сессия была закрыта (отключение), а окно доступа ещё идёт: новая сессия.
    final r = await _createSession(idempotencyKey, nodeId);
    return _peerFrom('${r.session['id']}', _map(r.session['configuration']));
  }

  @override
  Future<TrialInfo?> getCurrentTrial() async {
    final started = _trialStarted();
    final r = await _send('GET', 'sessions/');
    if (started == null) return null;
    final trial = _trialAt(started, r.serverTime);
    final sessionId = _prefs.getString(kSessionId);

    if (trial.state == TrialState.expired) {
      // Окно закончилось по часам сервера: закрываем сессию на сервере,
      // чтобы агент снял пир. Бэкенд сам 30 минут не считает.
      if (sessionId != null) await _closeSession(sessionId);
      return trial;
    }

    if (sessionId != null) {
      final list = r.body is Map ? (r.body! as Map)['results'] : r.body;
      final s = (list as List? ?? const [])
          .map(_map)
          .where((e) => '${e['id']}' == sessionId)
          .firstOrNull;
      final alive = s != null &&
          (s['status'] == 'connecting' || s['status'] == 'connected');
      if (alive) {
        // Heartbeat держит сессию: без него бэкенд снимет её через 5 минут.
        try {
          await _send('POST', 'sessions/$sessionId/heartbeat/', body: {});
        } on ApiRejected {
          await _forgetSession();
        }
      } else {
        await _forgetSession();
      }
    }
    return trial;
  }

  @override
  Future<void> deletePeer(String peerId) async {
    await _closeSession(peerId);
  }

  @override
  Future<void> deleteInstallation() async =>
      // В бэкенде нет удаления устройства (есть только DELETE /me/ для аккаунта).
      throw const ApiNotInContract('DELETE device');

  // ------------------------------------------------------------- helpers

  Future<({Map<String, Object?> session, DateTime serverTime})> _createSession(
      String idempotencyKey, String? nodeId) async {
    if (nodeId == null && _serverId == null) await getNodes();
    final server = nodeId ?? _serverId;
    if (server == null) throw const ApiRejected(403, 'NO_CAPACITY');
    final deviceId = _prefs.getString(kDeviceId);
    if (deviceId == null) throw const ApiRejected(401);
    // Открытый ключ WireGuard создаётся на телефоне (Kotlin, Keystore).
    // Закрытый ключ сюда не приходит и на сервер не уходит.
    final publicKey = await _keys.publicKey();
    final r = await _send('POST', 'sessions/', body: {
      'device_id': deviceId,
      'server_id': server,
      'protocol': 'wireguard',
      'client_public_key': publicKey,
      'idempotency_key': idempotencyKey,
    });
    final s = _map(r.body);
    await _prefs.setString(kSessionId, '${s['id']}');
    await _prefs.setString(kSessionConfig, jsonEncode(s['configuration']));
    return (session: s, serverTime: r.serverTime);
  }

  Future<void> _closeSession(String id) async {
    try {
      await _send('DELETE', 'sessions/${Uri.encodeComponent(id)}/',
          allowNotFound: true);
    } finally {
      if (_prefs.getString(kSessionId) == id) await _forgetSession();
    }
  }

  Future<void> _forgetSession() async {
    await _prefs.remove(kSessionId);
    await _prefs.remove(kSessionConfig);
  }

  DateTime? _trialStarted() {
    final raw = _prefs.getString(kTrialStarted);
    return raw == null ? null : DateTime.parse(raw).toUtc();
  }

  TrialInfo _trialAt(DateTime startedAt, DateTime serverTime) {
    final deadline = startedAt.add(kTrialLength);
    return TrialInfo(
      id: startedAt.toIso8601String(),
      state: serverTime.isBefore(deadline) ? TrialState.active : TrialState.expired,
      serverTime: serverTime,
      deadline: deadline,
    );
  }

  PeerInfo _peerFrom(String id, Map<String, Object?> cfg) => PeerInfo(
        id: id,
        tunnelAddress: '${cfg['internal_ip'] ?? ''}',
        serverConfig: {
          ...cfg,
          if (_serverLabel != null) 'label': _serverLabel,
        },
      );

  static String _randomId() {
    final r = Random.secure();
    final b = List<int>.generate(16, (_) => r.nextInt(256));
    return b.map((x) => x.toRadixString(16).padLeft(2, '0')).join();
  }
}
