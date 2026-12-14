import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:omnitunnel/app/providers.dart';
import 'package:omnitunnel/app/settings.dart';
import 'package:omnitunnel/data/fakes.dart';
import 'package:omnitunnel/platform/byo_store.dart';
import 'package:omnitunnel/platform/vpn_channel.dart';

import 'helpers.dart';

void main() {
  group('что уходит в Kotlin', () {
    test('по умолчанию — все приложения', () {
      expect(SplitTunnel.everything.toMap(), {'split': 'all', 'apps': <String>[]});
    });

    test('«все, кроме» без выбранных — это все', () {
      const s = SplitTunnel(mode: SplitMode.exclude);
      expect(s.toMap()['split'], 'all');
    });

    test('«только выбранные» — список пакетов по порядку', () {
      const s = SplitTunnel(mode: SplitMode.only, apps: {'b.app', 'a.app'});
      expect(s.toMap(), {
        'split': 'only',
        'apps': ['a.app', 'b.app'],
      });
    });

    test('запрос connect несёт настройку', () {
      final r = TunnelRequest.byo(
          split: const SplitTunnel(mode: SplitMode.exclude, apps: {'kg.mbank'}));
      expect(r.toMap(), {'mode': 'byo', 'split': 'exclude', 'apps': ['kg.mbank']});
    });
  });

  testWidgets('выбор режима и приложений сохраняется', (tester) async {
    final c = await pumpApp(tester,
        api: fastApi(), vpn: fastVpn(), location: '/settings/apps');

    // В режиме «все приложения» списка нет.
    expect(find.byKey(const Key('app-kg.mbank')), findsNothing);

    await tester.tap(find.byKey(const Key('split-mode-exclude')));
    await settle(tester);
    await tester.ensureVisible(find.byKey(const Key('app-kg.mbank')));
    await tester.tap(find.byKey(const Key('app-kg.mbank')));
    await settle(tester);

    expect(find.text('Выбрано: 1'), findsOneWidget);
    final s = c.read(settingsProvider).split;
    expect(s.mode, SplitMode.exclude);
    expect(s.apps, {'kg.mbank'});
    final prefs = c.read(sharedPrefsProvider);
    expect(prefs.getString(SettingsController.kSplitMode), 'exclude');
    expect(prefs.getStringList(SettingsController.kSplitApps), ['kg.mbank']);
  });

  testWidgets('поиск по названию', (tester) async {
    await pumpApp(tester,
        api: fastApi(), vpn: fastVpn(), location: '/settings/apps');
    await tester.tap(find.byKey(const Key('split-mode-only')));
    await settle(tester);
    expect(find.byKey(const Key('apps-only-empty')), findsOneWidget);

    await tester.enterText(find.byKey(const Key('apps-search')), 'tele');
    await settle(tester);
    expect(find.text('Telegram'), findsOneWidget);
    expect(find.text('Instagram'), findsNothing);
  });

  testWidgets('доступ на 30 минут подключается с выбранными приложениями',
      (tester) async {
    final vpn = fastVpn();
    final c =
        await pumpApp(tester, api: fastApi(), vpn: vpn, location: '/managed');
    final s = c.read(settingsProvider.notifier);
    await s.setSplitMode(SplitMode.only);
    await s.toggleSplitApp('org.telegram.messenger');
    await settle(tester);

    await tester.tap(find.byKey(const Key('access-orb')));
    await settle(tester);

    expect(vpn.lastRequest, isNotNull);
    expect(vpn.lastRequest!.toMap()['mode'], 'managed');
    expect(vpn.lastRequest!.toMap()['split'], 'only');
    expect(vpn.lastRequest!.toMap()['apps'], ['org.telegram.messenger']);
    expect(find.text('только выбранные (1)'), findsOneWidget);
  });

  testWidgets('свой конфиг тоже учитывает выбор', (tester) async {
    final vpn = fastVpn();
    final c = await pumpApp(
      tester,
      api: fastApi(),
      vpn: vpn,
      byo: FakeByoStore(
        latency: Duration.zero,
        initial: const ByoSummary(
            endpoint: 'vpn.test:51820', tunnelAddress: '10.9.0.2/32'),
      ),
      location: '/byo',
    );
    await c.read(settingsProvider.notifier).setSplitMode(SplitMode.exclude);
    await c.read(settingsProvider.notifier).toggleSplitApp('kg.mbank');

    await tester.tap(find.text('Подключить'));
    await settle(tester);

    expect(vpn.lastRequest!.toMap(),
        {'mode': 'byo', 'split': 'exclude', 'apps': ['kg.mbank']});
  });
}
