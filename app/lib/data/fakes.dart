import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../app/providers.dart';
import '../features/managed/server_picker.dart';
import '../platform/app_list.dart';
import '../platform/byo_store.dart';
import '../platform/installation_keys.dart';
import '../platform/vpn_channel.dart';
import 'api/models.dart';
import 'api/omni_api.dart';

/// Заглушки для работы без API Django и без Kotlin channel.
/// Ведут себя по правилам ТЗ: ACTIVE только после «ACK узла»,
/// срок задаёт «сервер», вторая выдача — 403.
/// В промышленной сборке не используются (OT_FAKES=false).
enum FakeScenario {
  ok,
  offline,
  serverDown,
  noCapacity,
  slowAgent,
  permissionDenied,
  permissionDeniedPermanently,
  expired,

  /// Во время подключения другой сервер становится заметно быстрее —
  /// для показа умного выбора сервера.
  betterServer;

  static FakeScenario parse(String raw) => switch (raw) {
        'offline' => offline,
        'server_down' => serverDown,
        'no_capacity' => noCapacity,
        'slow_agent' => slowAgent,
        'permission_denied' => permissionDenied,
        'permission_denied_permanently' => permissionDeniedPermanently,
        'expired' => expired,
        'better_server' => betterServer,
        _ => ok,
      };
}

Future<void> _wait(Duration d) =>
    d > Duration.zero ? Future<void>.delayed(d) : Future<void>.value();

class FakeOmniApi implements OmniApi {
  FakeOmniApi({
    this.scenario = FakeScenario.ok,
    this.latency = const Duration(milliseconds: 400),
    this.provisioningTime = const Duration(seconds: 2),
    DateTime Function()? serverNow,
    TrialInfo? initialTrial,
    PeerInfo? initialPeer,
  })  : _serverNow = serverNow ??
            // Часы «сервера» нарочно сдвинуты от часов телефона:
            // таймер обязан показывать время сервера.
            (() => DateTime.now().toUtc().subtract(const Duration(minutes: 2))),
        _trial = initialTrial,
        _peer = initialPeer {
    if (scenario == FakeScenario.expired) {
      final now = _serverNow();
      _trial = TrialInfo(
        id: 'trial-1',
        state: TrialState.active,
        serverTime: now,
        deadline: now.subtract(const Duration(seconds: 1)),
      );
    }
  }

  final FakeScenario scenario;
  final Duration latency;
  final Duration provisioningTime;
  final DateTime Function() _serverNow;

  /// Журнал вызовов — для тестов «ноль запросов в BYO».
  final List<String> calls = [];

  TrialInfo? _trial;
  PeerInfo? _peer;
  DateTime? _requestedAt;

  /// К каким серверам подключалось приложение — для тестов умного выбора.
  final List<String> peerNodes = [];

  static const nodes = [
    NodeInfo(id: 'bish-1', label: 'Бишкек', alive: true, load: 0.35),
    NodeInfo(id: 'ala-1', label: 'Алматы', alive: true, load: 0.20),
    NodeInfo(id: 'tas-1', label: 'Ташкент', alive: true, load: 0.60),
  ];

  Future<void> _net(String call) async {
    calls.add(call);
    await _wait(latency);
    if (scenario == FakeScenario.offline) throw const ApiOffline();
    if (scenario == FakeScenario.serverDown) throw const ApiUnavailable();
  }

  TrialInfo _advance() {
    final now = _serverNow();
    var t = _trial!;
    if (t.state == TrialState.provisioning &&
        scenario != FakeScenario.slowAgent &&
        now.difference(_requestedAt ?? now) >= provisioningTime) {
      // ACK узла получен: срок считается от этого момента.
      t = TrialInfo(
          id: t.id,
          state: TrialState.active,
          serverTime: now,
          deadline: now.add(const Duration(minutes: 30)));
    }
    if (t.state == TrialState.active && !now.isBefore(t.deadline!)) {
      t = TrialInfo(
          id: t.id,
          state: TrialState.expired,
          serverTime: now,
          deadline: t.deadline);
      _peer = null;
    }
    _trial = t;
    return TrialInfo(
        id: t.id, state: t.state, serverTime: now, deadline: t.deadline);
  }

  @override
  Future<void> registerInstallation({
    required String publicKey,
    required int consentVersion,
  }) =>
      _net('POST /installations');

  @override
  Future<List<NodeInfo>> getNodes() async {
    await _net('GET /nodes');
    return nodes;
  }

  @override
  Future<TrialInfo> createTrial(
      {required String idempotencyKey, String? nodeId}) async {
    await _net('POST /trials');
    if (scenario == FakeScenario.noCapacity) {
      throw const ApiRejected(403, 'NO_CAPACITY');
    }
    if (_trial != null) {
      final t = _advance();
      if (t.state == TrialState.active ||
          t.state == TrialState.provisioning ||
          t.state == TrialState.expired) {
        throw const ApiRejected(403, 'TRIAL_EXISTS');
      }
    }
    _requestedAt = _serverNow();
    _trial = TrialInfo(
        id: 'trial-1', state: TrialState.provisioning, serverTime: _requestedAt!);
    return _trial!;
  }

  @override
  Future<TrialInfo?> getCurrentTrial() async {
    await _net('GET /trials/current');
    if (_trial == null) return null;
    return _advance();
  }

  @override
  Future<PeerInfo> createPeer(
      {required String idempotencyKey, String? nodeId}) async {
    await _net('POST /peers');
    if (_trial == null || _advance().state != TrialState.active) {
      throw const ApiRejected(403, 'NO_ACTIVE_TRIAL');
    }
    final node = nodeId ?? nodes.first.id;
    if (_peer != null) return _peer!;
    peerNodes.add(node);
    return _peer = PeerInfo(
      id: 'peer-${peerNodes.length}',
      tunnelAddress: '10.8.0.${11 + peerNodes.length}',
      serverConfig: {
        'endpoint': '$node.example.invalid:51820',
        'public_key': 'SERVER_PUBLIC_KEY',
      },
    );
  }

  @override
  Future<void> deletePeer(String peerId) async {
    await _net('DELETE /peers/$peerId');
    _peer = null;
  }

  @override
  Future<void> deleteInstallation() async {
    await _net('DELETE installation');
    _trial = null;
    _peer = null;
  }
}

class FakeVpnChannel implements VpnChannel {
  FakeVpnChannel({
    this.scenario = FakeScenario.ok,
    this.connectDelay = const Duration(milliseconds: 1200),
    TunnelStatus initial = TunnelStatus.disconnected,
  }) : _status = initial;

  final FakeScenario scenario;

  /// null — туннель навсегда остаётся в connecting (для теста честного состояния).
  final Duration? connectDelay;

  final List<String> calls = [];

  /// Последний запрос connect — для проверки split tunneling.
  TunnelRequest? lastRequest;
  final StreamController<TunnelStatus> _ctrl = StreamController.broadcast();
  TunnelStatus _status;
  int _attempt = 0;

  void _emit(TunnelStatus s) {
    _status = s;
    _ctrl.add(s);
  }

  @override
  Future<VpnPermission> prepareVpn() async {
    calls.add('prepareVpn');
    return switch (scenario) {
      FakeScenario.permissionDenied => VpnPermission.denied,
      FakeScenario.permissionDeniedPermanently =>
        VpnPermission.deniedPermanently,
      _ => VpnPermission.granted,
    };
  }

  @override
  Future<void> connect(TunnelRequest request) async {
    calls.add('connect:${request.mode}');
    lastRequest = request;
    final attempt = ++_attempt;
    _emit(TunnelStatus.connecting);
    final d = connectDelay;
    if (d == null) return;
    await _wait(d);
    if (attempt == _attempt && _status == TunnelStatus.connecting) {
      _emit(TunnelStatus.connected);
    }
  }

  @override
  Future<void> disconnect() async {
    calls.add('disconnect');
    _attempt++;
    _emit(TunnelStatus.disconnected);
  }

  @override
  Future<TunnelStatus> getState() async => _status;

  @override
  Stream<TunnelStatus> watchState() async* {
    yield _status;
    yield* _ctrl.stream;
  }
}

class FakeInstallationKeys implements InstallationKeys {
  @override
  Future<String> publicKey() async => 'FAKE_PUBLIC_KEY';

  @override
  Future<Map<String, String>> authHeaders({
    required String method,
    required String path,
    String? body,
  }) async =>
      const {};

  @override
  Future<void> reset() async {}
}

/// Разбор в заглушке — только для показа экранов. Настоящий разбор,
/// шифрование и хранение делает Kotlin (MOB-202). Ключ здесь не хранится.
class FakeByoStore implements ByoConfigStore {
  FakeByoStore({ByoSummary? initial, this.latency = const Duration(milliseconds: 300)})
      : _saved = initial;

  final Duration latency;
  ByoSummary? _saved;

  static const _sample = ByoSummary(
      endpoint: 'vpn.example.com:51820', tunnelAddress: '10.0.0.2/32');

  @override
  Future<ByoSummary?> load() async {
    await _wait(latency);
    return _saved;
  }

  @override
  Future<ByoImportResult> importText(String text) async {
    await _wait(latency);
    if (text.length > kByoMaxConfigChars) {
      return const ByoRejected(ByoRejectReason.tooLarge);
    }
    String? field(String name) {
      final m = RegExp('^\\s*$name\\s*=\\s*(.+)\$',
              multiLine: true, caseSensitive: false)
          .firstMatch(text);
      return m?.group(1)?.trim();
    }

    final hasSections = text.contains('[Interface]') && text.contains('[Peer]');
    final endpoint = field('Endpoint');
    final address = field('Address');
    if (!hasSections ||
        field('PrivateKey') == null ||
        endpoint == null ||
        address == null) {
      return const ByoRejected(ByoRejectReason.invalid);
    }
    _saved = ByoSummary(endpoint: endpoint, tunnelAddress: address);
    return ByoImported(_saved!);
  }

  @override
  Future<ByoImportResult> importFile() async {
    await _wait(latency);
    _saved = _sample;
    return const ByoImported(_sample);
  }

  @override
  Future<ByoImportResult> importQr() async {
    await _wait(latency);
    _saved = _sample;
    return const ByoImported(_sample);
  }

  @override
  Future<void> delete() async {
    await _wait(latency);
    _saved = null;
  }
}

/// Примерный список приложений телефона.
class FakeAppList implements AppListSource {
  const FakeAppList();

  static const apps = [
    InstalledApp(packageName: 'kg.mbank', label: 'MBANK'),
    InstalledApp(packageName: 'kg.optima24', label: 'Optima24'),
    InstalledApp(packageName: 'kg.bakai24', label: 'Bakai24'),
    InstalledApp(packageName: 'com.instagram.android', label: 'Instagram'),
    InstalledApp(packageName: 'org.telegram.messenger', label: 'Telegram'),
    InstalledApp(packageName: 'com.whatsapp', label: 'WhatsApp'),
    InstalledApp(packageName: 'com.google.android.youtube', label: 'YouTube'),
    InstalledApp(packageName: 'com.android.chrome', label: 'Chrome'),
    InstalledApp(packageName: 'com.zhiliaoapp.musically', label: 'TikTok'),
    InstalledApp(packageName: 'ru.dublgis.dgismobile', label: '2ГИС'),
  ];

  @override
  Future<List<InstalledApp>> load() async =>
      [...apps]..sort((a, b) => a.label.toLowerCase().compareTo(b.label.toLowerCase()));
}

/// Замер серверов без сети. Время ответа задано заранее; в сценарии
/// [FakeScenario.betterServer] Алматы со второй проверки становится быстрее всех.
class FakeServerProbe implements ServerProbe {
  FakeServerProbe({this.scenario = FakeScenario.ok, Map<String, int>? ms})
      : ms = ms ?? {'bish-1': 60, 'ala-1': 140, 'tas-1': 220};

  final FakeScenario scenario;
  final Map<String, int> ms;
  int rounds = 0;

  @override
  bool canMeasure(NodeInfo node) => true;

  @override
  Future<Duration?> measure(NodeInfo node) async {
    if (node.id == FakeOmniApi.nodes.first.id) rounds++;
    if (scenario == FakeScenario.betterServer && rounds >= 2) ms['ala-1'] = 20;
    final v = ms[node.id];
    return v == null ? null : Duration(milliseconds: v);
  }
}

/// Подмены провайдеров для сборки на заглушках.
List<Override> fakeOverrides(FakeScenario scenario) => [
      serverProbeProvider.overrideWithValue(FakeServerProbe(scenario: scenario)),
      appListProvider.overrideWithValue(const FakeAppList()),
      // На заглушках сервер лучше ищется чаще, чтобы это было видно на показе.
      managedTimingProvider
          .overrideWithValue(const ManagedTiming(pickEvery: Duration(seconds: 8))),
      omniApiProvider.overrideWithValue(FakeOmniApi(scenario: scenario)),
      vpnChannelProvider.overrideWithValue(FakeVpnChannel(scenario: scenario)),
      installationKeysProvider.overrideWithValue(FakeInstallationKeys()),
      byoStoreProvider.overrideWithValue(FakeByoStore()),
    ];
