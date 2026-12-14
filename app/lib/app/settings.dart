import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../platform/vpn_channel.dart';
import 'providers.dart';

/// Локальные настройки. Здесь нет ни ключей, ни конфигов, ни адресов:
/// ключи — в Keystore (Kotlin), конфиг BYO — в зашифрованном хранилище Kotlin.
class AppSettings {
  const AppSettings({
    this.languageCode,
    this.consentVersion,
    this.registered = false,
    this.autoServer = true,
    this.split = SplitTunnel.everything,
  });

  /// 'ru' или 'ky'. null — язык ещё не выбран (первый запуск).
  final String? languageCode;

  /// Версия принятого согласия. null — согласия нет.
  final int? consentVersion;

  /// Установка зарегистрирована на сервере (POST /installations прошёл).
  final bool registered;

  /// Умный выбор сервера: приложение само берёт лучший и переключается.
  final bool autoServer;

  /// Какие приложения идут через VPN. Хранится только на телефоне.
  final SplitTunnel split;

  AppSettings copyWith({
    String? languageCode,
    int? consentVersion,
    bool clearConsent = false,
    bool? registered,
    bool? autoServer,
    SplitTunnel? split,
  }) =>
      AppSettings(
        languageCode: languageCode ?? this.languageCode,
        consentVersion: clearConsent ? null : consentVersion ?? this.consentVersion,
        registered: registered ?? this.registered,
        autoServer: autoServer ?? this.autoServer,
        split: split ?? this.split,
      );
}

class SettingsController extends Notifier<AppSettings> {
  static const kLang = 'ot.lang';
  static const kConsent = 'ot.consent_version';
  static const kRegistered = 'ot.registered';
  static const kAutoServer = 'ot.auto_server';
  static const kSplitMode = 'ot.split.mode';
  static const kSplitApps = 'ot.split.apps';

  @override
  AppSettings build() {
    final p = ref.watch(sharedPrefsProvider);
    return AppSettings(
      languageCode: p.getString(kLang),
      consentVersion: p.getInt(kConsent),
      registered: p.getBool(kRegistered) ?? false,
      autoServer: p.getBool(kAutoServer) ?? true,
      split: SplitTunnel(
        mode: SplitMode.parse(p.getString(kSplitMode)),
        apps: (p.getStringList(kSplitApps) ?? const <String>[]).toSet(),
      ),
    );
  }

  Future<void> setLanguage(String code) async {
    await ref.read(sharedPrefsProvider).setString(kLang, code);
    state = state.copyWith(languageCode: code);
  }

  Future<void> acceptConsent(int version) async {
    await ref.read(sharedPrefsProvider).setInt(kConsent, version);
    state = state.copyWith(consentVersion: version);
  }

  Future<void> setAutoServer(bool on) async {
    await ref.read(sharedPrefsProvider).setBool(kAutoServer, on);
    state = state.copyWith(autoServer: on);
  }

  Future<void> setSplitMode(SplitMode mode) async {
    await ref.read(sharedPrefsProvider).setString(kSplitMode, mode.name);
    state = state.copyWith(split: SplitTunnel(mode: mode, apps: state.split.apps));
  }

  Future<void> toggleSplitApp(String packageName) async {
    final apps = {...state.split.apps};
    if (!apps.remove(packageName)) apps.add(packageName);
    await ref
        .read(sharedPrefsProvider)
        .setStringList(kSplitApps, apps.toList()..sort());
    state = state.copyWith(split: SplitTunnel(mode: state.split.mode, apps: apps));
  }

  Future<void> markRegistered() async {
    await ref.read(sharedPrefsProvider).setBool(kRegistered, true);
    state = state.copyWith(registered: true);
  }

  /// После удаления данных: согласие и регистрация сбрасываются, язык остаётся.
  Future<void> resetInstallation() async {
    final p = ref.read(sharedPrefsProvider);
    await p.remove(kConsent);
    await p.remove(kRegistered);
    state = state.copyWith(clearConsent: true, registered: false);
  }
}

final settingsProvider =
    NotifierProvider<SettingsController, AppSettings>(SettingsController.new);
