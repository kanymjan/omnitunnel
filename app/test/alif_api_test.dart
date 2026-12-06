import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:omnitunnel/data/api/alif_omni_api.dart';
import 'package:omnitunnel/data/api/models.dart';
import 'package:omnitunnel/data/api/omni_api.dart';
import 'package:omnitunnel/platform/installation_keys.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Открытый ключ WireGuard: 32 байта в base64. Закрытого здесь нет.
class _Keys implements InstallationKeys {
  @override
  Future<String> publicKey() async => base64Encode(List<int>.filled(32, 7));
  @override
  Future<Map<String, String>> authHeaders(
          {required String method, required String path, String? body}) async =>
      const {};
  @override
  Future<void> reset() async {}
}

/// Ответы в том же виде, что отдаёт backend/ (проверено на запущенном Django).
class _FakeBackend {
  DateTime now = DateTime.utc(2026, 12, 6, 9, 0);
  bool requireAd = false;
  final calls = <String>[];
  final sessions = <Map<String, Object?>>[];

  http.Response _json(Object? body, [int status = 200]) => http.Response(
        jsonEncode(body),
        status,
        headers: {
          'content-type': 'application/json',
          'date': HttpDate.format(now),
        },
      );

  Future<http.Response> handle(http.Request r) async {
    final path = r.url.path.replaceFirst('/api/v1/', '');
    calls.add('${r.method} $path');
    final authed = r.headers['X-Device-ID'] == 'dev-1' &&
        r.headers['X-Device-Token'] == 'tok-1';
    if (r.method == 'GET' && path == 'servers/') {
      return _json([
        {'id': 'srv-p', 'city': 'Dubai', 'is_premium_only': true, 'status': 'active'},
        {'id': 'srv-1', 'city': 'Bishkek', 'is_premium_only': false, 'status': 'active'},
      ]);
    }
    if (r.method == 'POST' && path == 'devices/') {
      return _json({'id': 'dev-1', 'device_token': 'tok-1'}, 201);
    }
    if (!authed) return _json({'detail': 'no auth'}, 401);
    if (r.method == 'POST' && path == 'sessions/') {
      if (requireAd) {
        return _json({'detail': 'Для бесплатного подключения нужно подтвердить рекламу.'}, 403);
      }
      final body = jsonDecode(r.body) as Map;
      expect(body['client_public_key'], isNotEmpty);
      expect(body.containsKey('private_key'), isFalse);
      final s = {
        'id': 'ses-${sessions.length + 1}',
        'status': 'connecting',
        'started_at': now.toIso8601String(),
        'configuration': {
          'protocol': 'wireguard',
          'endpoint': '203.0.113.10',
          'port': 51820,
          'internal_ip': '10.66.0.${sessions.length + 2}',
          'server_public_key': 'srvkey',
        },
      };
      sessions.insert(0, s);
      return _json(s, 201);
    }
    if (r.method == 'GET' && path == 'sessions/') {
      return _json([for (final s in sessions) {...s}..remove('configuration')]);
    }
    final hb = RegExp(r'^sessions/([^/]+)/heartbeat/$').firstMatch(path);
    if (r.method == 'POST' && hb != null) {
      final s = sessions.firstWhere((e) => e['id'] == hb.group(1));
      if (s['status'] != 'connecting' && s['status'] != 'connected') {
        return _json(['Сессия уже не активна.'], 400);
      }
      s['status'] = 'connected';
      return _json(s);
    }
    final del = RegExp(r'^sessions/([^/]+)/$').firstMatch(path);
    if (r.method == 'DELETE' && del != null) {
      final s = sessions.firstWhere((e) => e['id'] == del.group(1));
      s['status'] = 'revoke_pending';
      return _json(s);
    }
    return _json({'detail': 'not found'}, 404);
  }
}

void main() {
  late _FakeBackend be;
  late AlifOmniApi api;
  late SharedPreferences prefs;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    prefs = await SharedPreferences.getInstance();
    be = _FakeBackend();
    api = AlifOmniApi(
      base: 'http://10.0.2.2:8000',
      keys: _Keys(),
      prefs: prefs,
      client: MockClient(be.handle),
    );
  });

  test('регистрация устройства сохраняет токен и не повторяется', () async {
    await api.registerInstallation(publicKey: 'k', consentVersion: 1);
    await api.registerInstallation(publicKey: 'k', consentVersion: 1);
    expect(be.calls.where((c) => c == 'POST devices/'), hasLength(1));
    expect(prefs.getString(AlifOmniApi.kDeviceToken), 'tok-1');
  });

  test('узлы: только бесплатные серверы, подпись — город', () async {
    final nodes = await api.getNodes();
    expect(nodes.map((n) => n.label), ['Bishkek']);
    expect(nodes.single.alive, isTrue);
  });

  test('полный цикл: выдача, пир, heartbeat, отключение, истечение по часам сервера',
      () async {
    await api.registerInstallation(publicKey: 'k', consentVersion: 1);
    expect(await api.getCurrentTrial(), isNull);

    final trial = await api.createTrial(idempotencyKey: 'i1');
    expect(trial.state, TrialState.active);
    expect(trial.remainingAtServer, const Duration(minutes: 30));

    final peer = await api.createPeer(idempotencyKey: 'p1');
    expect(peer.tunnelAddress, '10.66.0.2');
    expect(peer.serverConfig['endpoint'], '203.0.113.10');

    // Прошло 10 минут по часам сервера: остаток считает сервер, есть heartbeat.
    be.now = be.now.add(const Duration(minutes: 10));
    final mid = await api.getCurrentTrial();
    expect(mid!.remainingAtServer, const Duration(minutes: 20));
    expect(be.calls, contains('POST sessions/ses-1/heartbeat/'));
    expect(be.sessions.first['status'], 'connected');

    // Отключение закрывает сессию, окно доступа идёт дальше.
    await api.deletePeer(peer.id);
    expect(be.sessions.first['status'], 'revoke_pending');
    expect((await api.getCurrentTrial())!.state, TrialState.active);

    // Повторное подключение в том же окне — новая сессия.
    final again = await api.createPeer(idempotencyKey: 'p2');
    expect(again.id, 'ses-2');

    // Через 30 минут по серверу — истекло, сессия закрыта на сервере.
    be.now = be.now.add(const Duration(minutes: 21));
    final end = await api.getCurrentTrial();
    expect(end!.state, TrialState.expired);
    expect(be.sessions.first['status'], 'revoke_pending');
  });

  test('вторая выдача на установку не запрашивается (TRIAL_EXISTS)', () async {
    await api.registerInstallation(publicKey: 'k', consentVersion: 1);
    await api.createTrial(idempotencyKey: 'i1');
    await expectLater(
      api.createTrial(idempotencyKey: 'i2'),
      throwsA(isA<ApiRejected>().having((e) => e.code, 'code', 'TRIAL_EXISTS')),
    );
    expect(be.calls.where((c) => c == 'POST sessions/'), hasLength(1));
  });

  test('бэкенд требует рекламу — понятный код, выдачи нет', () async {
    be.requireAd = true;
    await api.registerInstallation(publicKey: 'k', consentVersion: 1);
    await expectLater(
      api.createTrial(idempotencyKey: 'i1'),
      throwsA(isA<ApiRejected>()
          .having((e) => e.status, 'status', 403)
          .having((e) => e.code, 'code', 'AD_REQUIRED')),
    );
    expect(await api.getCurrentTrial(), isNull);
  });
}
