import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:omnitunnel/app/providers.dart';
import 'package:omnitunnel/data/fakes.dart';

import 'helpers.dart';

const _fastPick = ManagedTiming(
  poll: Duration(milliseconds: 10),
  slowAfter: Duration(seconds: 30),
  resync: Duration(seconds: 30),
  tick: Duration(milliseconds: 200),
  pickEvery: Duration(milliseconds: 300),
);

Future<void> _connect(WidgetTester tester) async {
  await tester.tap(find.byKey(const Key('access-orb')));
  await settle(tester);
}

Future<void> _waitChecks(WidgetTester tester, int checks) async {
  for (var i = 0; i < checks * 4; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

void main() {
  testWidgets('выбирает самый быстрый сервер и показывает почему', (tester) async {
    final api = fastApi();
    await pumpApp(tester,
        api: api, vpn: fastVpn(), location: '/managed', timing: _fastPick);
    await _connect(tester);
    expect(api.peerNodes, ['bish-1']); // 60 мс — быстрее всех
    expect(find.text('Бишкек'), findsOneWidget);
    expect(find.byKey(const Key('auto-reason')), findsOneWidget);
    expect(find.text('самый быстрый'), findsOneWidget);
  });

  testWidgets('появился сервер лучше — переключается сам', (tester) async {
    final api = fastApi();
    await pumpApp(tester,
        api: api,
        vpn: fastVpn(),
        location: '/managed',
        timing: _fastPick,
        probe: FakeServerProbe(scenario: FakeScenario.betterServer));
    await _connect(tester);
    expect(api.peerNodes, ['bish-1']);

    await _waitChecks(tester, 8);
    expect(api.peerNodes, ['bish-1', 'ala-1']);
    expect(api.calls, contains('DELETE /peers/peer-1'));
    expect(find.text('Алматы'), findsOneWidget);
    expect(find.byKey(const Key('auto-switched')), findsOneWidget);
    expect(find.text('Подключено'), findsOneWidget);
  });

  testWidgets('автовыбор выключен — не переключается', (tester) async {
    final api = fastApi();
    await pumpApp(tester,
        api: api,
        vpn: fastVpn(),
        location: '/managed',
        timing: _fastPick,
        autoServer: false,
        probe: FakeServerProbe(scenario: FakeScenario.betterServer));
    await _connect(tester);
    await _waitChecks(tester, 8);
    expect(api.peerNodes, ['bish-1']);
    expect(find.byKey(const Key('auto-reason')), findsNothing);
  });

  testWidgets('переключатель в настройках сохраняется', (tester) async {
    final c = await pumpApp(tester,
        api: fastApi(), vpn: fastVpn(), location: '/settings');
    expect(find.byKey(const Key('auto-server-switch')), findsOneWidget);
    await tester.tap(find.byKey(const Key('auto-server-switch')));
    await settle(tester);
    expect(c.read(sharedPrefsProvider).getBool('ot.auto_server'), isFalse);
  });
}
