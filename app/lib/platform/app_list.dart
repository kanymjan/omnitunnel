import 'package:flutter/services.dart';

/// Приложение на телефоне, которое можно пустить через VPN или мимо него.
class InstalledApp {
  const InstalledApp({required this.packageName, required this.label});

  /// Например, com.instagram.android. Его Kotlin передаёт в VpnService.
  final String packageName;
  final String label;
}

/// Список приложений телефона. Его даёт Kotlin: только приложения с иконкой
/// на рабочем столе (intent MAIN/LAUNCHER в `<queries>` манифеста), без
/// разрешения QUERY_ALL_PACKAGES. Список не уходит на сервер.
abstract interface class AppListSource {
  Future<List<InstalledApp>> load();
}

class MethodChannelAppList implements AppListSource {
  const MethodChannelAppList(
      [this._ch = const MethodChannel('omnitunnel/apps')]);

  final MethodChannel _ch;

  @override
  Future<List<InstalledApp>> load() async {
    final raw = await _ch.invokeListMethod<Map<Object?, Object?>>('listApps');
    final apps = [
      for (final m in raw ?? const <Map<Object?, Object?>>[])
        if (m['package'] is String)
          InstalledApp(
            packageName: m['package']! as String,
            label: (m['label'] as String?) ?? m['package']! as String,
          ),
    ]..sort((a, b) => a.label.toLowerCase().compareTo(b.label.toLowerCase()));
    return apps;
  }
}
