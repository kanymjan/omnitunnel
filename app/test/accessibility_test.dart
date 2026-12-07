import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:omnitunnel/data/fakes.dart';

import 'helpers.dart';

/// Крупный шрифт и маленький экран: на каждом экране ничего не вылезает
/// за край (переполнение Flutter считает ошибкой, и тест падает).
///
/// MOB-501: крупный шрифт и поворот. Маленький телефон: 360×640 dp,
/// в конце — тот же телефон боком (640×360 dp). Масштаб шрифта: 1.0, 1.3 (настройка
/// Android «Крупный») и 2.0 (максимум в Android 14+). Оба языка: тексты на
/// кыргызском обычно длиннее.

const _small = Size(720, 1280); // при devicePixelRatio 2.0 → 360×640 dp
const _scales = [1.0, 1.3, 2.0];
const _langs = ['ru', 'ky'];

const _config = '[Interface]\n'
    'PrivateKey = SECRET_PRIVATE_KEY_123=\n'
    'Address = 10.9.0.2/32\n'
    '\n'
    '[Peer]\n'
    'PublicKey = SERVER_PUBLIC\n'
    'Endpoint = vpn.example.test:51820\n'
    'AllowedIPs = 0.0.0.0/0\n';

Future<void> _setScale(WidgetTester tester, double scale) async {
  tester.platformDispatcher.textScaleFactorTestValue = scale;
  addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
}

Future<void> _pumpSmall(
  WidgetTester tester, {
  required String? lang,
  String? location,
  bool consent = true,
  bool registered = true,
  FakeScenario scenario = FakeScenario.ok,
}) =>
    pumpApp(
      tester,
      api: fastApi(scenario: scenario),
      vpn: fastVpn(scenario: scenario),
      lang: lang,
      consent: consent,
      registered: registered,
      location: location,
      physicalSize: _small,
      devicePixelRatio: 2.0,
    );

/// Подписи кнопок из app_ru.arb и app_ky.arb.
const _t = {
  'ru': {'privacyAccept': 'Понятно', 'byoPaste': 'Вставить', 'byoSave': 'Сохранить'},
  'ky': {'privacyAccept': 'Түшүнүктүү', 'byoPaste': 'Коюу', 'byoSave': 'Сактоо'},
};

Future<void> _tapText(WidgetTester tester, String text) async {
  final f = find.text(text).last;
  await tester.ensureVisible(f);
  await tester.tap(f);
  await settle(tester);
}

void _noOverflow(WidgetTester tester, String where) {
  expect(tester.takeException(), isNull, reason: 'переполнение: $where');
}

void main() {
  for (final lang in _langs) {
    for (final scale in _scales) {
      final tag = '$lang ×$scale';

      testWidgets('выбор языка и режима — $tag', (tester) async {
        await _setScale(tester, scale);
        await _pumpSmall(tester, lang: null);
        _noOverflow(tester, 'язык');
        await _pumpSmall(tester, lang: lang);
        _noOverflow(tester, 'режим');
      });

      testWidgets('приватность и согласие — $tag', (tester) async {
        await _setScale(tester, scale);
        await _pumpSmall(tester,
            lang: lang, consent: false, registered: false, location: '/managed');
        _noOverflow(tester, 'приватность');
        await _tapText(tester, _t[lang]!['privacyAccept']!);
        _noOverflow(tester, 'согласие');
      });

      testWidgets('доступ на 30 минут: ожидание и подключено — $tag',
          (tester) async {
        await _setScale(tester, scale);
        await _pumpSmall(tester, lang: lang, location: '/managed');
        _noOverflow(tester, 'не подключено');
        await tester.ensureVisible(find.byKey(const Key('access-orb')));
        await tester.tap(find.byKey(const Key('access-orb')));
        await settle(tester);
        _noOverflow(tester, 'подключено, таймер');
      });

      for (final s in [
        FakeScenario.noCapacity,
        FakeScenario.serverDown,
        FakeScenario.offline,
        FakeScenario.permissionDeniedPermanently,
      ]) {
        testWidgets('экран сбоя ${s.name} — $tag', (tester) async {
          await _setScale(tester, scale);
          await _pumpSmall(tester, lang: lang, location: '/managed', scenario: s);
          // Офлайн и «сервер недоступен» видны сразу, без нажатия.
          final orb = find.byKey(const Key('access-orb'));
          if (orb.evaluate().isNotEmpty) {
            await tester.ensureVisible(orb);
            await tester.tap(orb, warnIfMissed: false);
            await settle(tester);
          }
          _noOverflow(tester, 'сбой ${s.name}');
        });
      }

      testWidgets('свой конфиг: пусто, вставка, сохранён — $tag',
          (tester) async {
        await _setScale(tester, scale);
        tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          SystemChannels.platform,
          (call) async =>
              call.method == 'Clipboard.getData' ? {'text': _config} : null,
        );
        addTearDown(() => tester.binding.defaultBinaryMessenger
            .setMockMethodCallHandler(SystemChannels.platform, null));

        await _pumpSmall(tester, lang: lang, location: '/byo');
        _noOverflow(tester, 'пусто');
        await _tapText(tester, _t[lang]!['byoPaste']!);
        _noOverflow(tester, 'вставка');
        await tester.ensureVisible(find.byKey(const Key('byo-paste-from-clipboard')));
        await tester.tap(find.byKey(const Key('byo-paste-from-clipboard')));
        await settle(tester);
        _noOverflow(tester, 'предпросмотр');
        await _tapText(tester, _t[lang]!['byoSave']!);
        _noOverflow(tester, 'сохранён');
      });

      testWidgets('настройки — $tag', (tester) async {
        await _setScale(tester, scale);
        await _pumpSmall(tester, lang: lang, location: '/settings');
        _noOverflow(tester, 'настройки');
        await _pumpSmall(tester, lang: lang, location: '/settings/privacy');
        _noOverflow(tester, 'приватность в настройках');
      });
    }
  }

  // Поворот: телефон боком, обычный и крупный шрифт.
  for (final lang in _langs) {
    for (final scale in [1.0, 1.3]) {
      testWidgets('поворот: режим, доступ, свой конфиг — $lang ×$scale',
          (tester) async {
        await _setScale(tester, scale);
        Future<void> pumpLand(String? location) => pumpApp(
              tester,
              api: fastApi(),
              vpn: fastVpn(),
              lang: lang,
              location: location,
              physicalSize: const Size(1280, 720),
              devicePixelRatio: 2.0,
            );
        await pumpLand(null);
        _noOverflow(tester, 'режим боком');
        await pumpLand('/managed');
        await tester.ensureVisible(find.byKey(const Key('access-orb')));
        await tester.tap(find.byKey(const Key('access-orb')));
        await settle(tester);
        _noOverflow(tester, 'подключено боком');
        await pumpLand('/byo');
        _noOverflow(tester, 'свой конфиг боком');
      });
    }
  }
}
