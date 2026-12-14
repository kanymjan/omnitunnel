import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/providers.dart';
import '../../app/router.dart';
import '../../app/settings.dart';
import '../../l10n/app_localizations.dart';
import '../../platform/app_list.dart';
import '../../platform/vpn_channel.dart';
import '../../ui/nav.dart';
import '../../ui/theme.dart';
import '../../ui/widgets.dart';

/// Split tunneling: какие приложения идут через VPN.
/// Список выбранных хранится только на телефоне и не уходит на сервер.
class AppsScreen extends ConsumerStatefulWidget {
  const AppsScreen({super.key});

  @override
  ConsumerState<AppsScreen> createState() => _AppsScreenState();
}

class _AppsScreenState extends ConsumerState<AppsScreen> {
  late Future<List<InstalledApp>> _apps;
  String _query = '';

  @override
  void initState() {
    super.initState();
    _apps = ref.read(appListProvider).load();
  }

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final split = ref.watch(settingsProvider.select((s) => s.split));
    final ctrl = ref.read(settingsProvider.notifier);

    Widget modeCard(SplitMode mode, String title, String body) {
      final selected = split.mode == mode;
      return Padding(
        padding: const EdgeInsets.only(bottom: 10),
        child: Semantics(
          selected: selected,
          inMutuallyExclusiveGroup: true,
          child: GlassCard(
            key: Key('split-mode-${mode.name}'),
            radius: 20,
            strong: selected,
            borderColor: selected ? OtColors.accentBright : null,
            borderWidth: selected ? 2 : 1,
            padding: const EdgeInsets.fromLTRB(16, 14, 16, 14),
            onTap: () => ctrl.setSplitMode(mode),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Icon(
                  selected
                      ? Icons.radio_button_checked_rounded
                      : Icons.radio_button_off_rounded,
                  color: selected ? OtColors.accentLight : OtColors.muted,
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(title, style: OtType.bodyStrong),
                      const SizedBox(height: 4),
                      Text(body, style: OtType.bodySmall),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      );
    }

    return OtScaffold(
      title: l.settingsAppsTitle,
      onBack: () => goBack(context, Routes.settings),
      body: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const SizedBox(height: 8),
          modeCard(SplitMode.all, l.settingsAppsModeAll, l.settingsAppsModeAllBody),
          modeCard(SplitMode.exclude, l.settingsAppsModeExclude, l.settingsAppsModeExcludeBody),
          modeCard(SplitMode.only, l.settingsAppsModeOnly, l.settingsAppsModeOnlyBody),
          if (split.mode != SplitMode.all) ...[
            const SizedBox(height: 10),
            if (split.mode == SplitMode.only && split.apps.isEmpty)
              Padding(
                padding: const EdgeInsets.only(bottom: 12),
                child: Text(
                  l.settingsAppsOnlyEmpty,
                  key: const Key('apps-only-empty'),
                  style: OtType.bodySmall.copyWith(color: OtColors.warning),
                ),
              ),
            TextField(
              key: const Key('apps-search'),
              onChanged: (v) => setState(() => _query = v.trim().toLowerCase()),
              style: OtType.bodyStrong,
              decoration: InputDecoration(
                hintText: l.settingsAppsSearch,
                hintStyle: OtType.body,
                prefixIcon: const Icon(Icons.search_rounded, color: OtColors.muted),
                filled: true,
                fillColor: OtColors.glass,
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(16),
                  borderSide: const BorderSide(color: OtColors.glassBorder),
                ),
                enabledBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(16),
                  borderSide: const BorderSide(color: OtColors.glassBorder),
                ),
                focusedBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(16),
                  borderSide: const BorderSide(color: OtColors.accentBright),
                ),
              ),
            ),
            const SizedBox(height: 10),
            Text('${l.settingsAppsSelected}: ${split.apps.length}',
                key: const Key('apps-selected-count'), style: OtType.label),
            const SizedBox(height: 8),
            FutureBuilder<List<InstalledApp>>(
              future: _apps,
              builder: (context, snap) {
                if (snap.hasError) {
                  return Text(l.settingsAppsLoadError, style: OtType.body);
                }
                if (!snap.hasData) {
                  return const Padding(
                    padding: EdgeInsets.all(24),
                    child: Center(child: CircularProgressIndicator()),
                  );
                }
                final apps = snap.data!
                    .where((a) =>
                        _query.isEmpty ||
                        a.label.toLowerCase().contains(_query) ||
                        a.packageName.toLowerCase().contains(_query))
                    .toList();
                if (apps.isEmpty) return Text(l.settingsAppsEmpty, style: OtType.body);
                return GlassCard(
                  radius: 20,
                  padding: const EdgeInsets.symmetric(vertical: 4),
                  child: Column(
                    children: [
                      for (final a in apps)
                        _AppRow(
                          app: a,
                          checked: split.apps.contains(a.packageName),
                          onTap: () => ctrl.toggleSplitApp(a.packageName),
                        ),
                    ],
                  ),
                );
              },
            ),
          ],
          const SizedBox(height: 14),
          Text(l.settingsAppsLocalNote, style: OtType.bodySmall),
        ],
      ),
    );
  }
}

class _AppRow extends StatelessWidget {
  const _AppRow({required this.app, required this.checked, required this.onTap});

  final InstalledApp app;
  final bool checked;
  final VoidCallback onTap;

  static const _colors = [
    OtColors.accentDeep,
    OtColors.indigo,
    OtColors.navy,
    Color(0xFF0E7490),
    Color(0xFF7C3AED),
  ];

  @override
  Widget build(BuildContext context) {
    final color = _colors[app.packageName.hashCode.abs() % _colors.length];
    final letter = app.label.isEmpty ? '?' : app.label.characters.first.toUpperCase();
    return InkWell(
      key: Key('app-${app.packageName}'),
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
        child: Row(
          children: [
            Container(
              width: 40,
              height: 40,
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: color,
                borderRadius: BorderRadius.circular(12),
              ),
              child: Text(letter, style: OtType.bodyStrong),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Text(app.label,
                  style: OtType.bodyStrong,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis),
            ),
            Checkbox(
              value: checked,
              onChanged: (_) => onTap(),
              activeColor: OtColors.accentBright,
              side: const BorderSide(color: OtColors.muted, width: 1.5),
            ),
          ],
        ),
      ),
    );
  }
}

/// Коротко: что идёт через VPN. Для настроек и экрана подключения.
String splitSummary(AppLocalizations l, SplitTunnel s) => switch (s.mode) {
      SplitMode.all => l.settingsAppsSummaryAll,
      SplitMode.exclude when s.apps.isEmpty => l.settingsAppsSummaryAll,
      SplitMode.exclude => '${l.settingsAppsSummaryExclude} (${s.apps.length})',
      SplitMode.only => '${l.settingsAppsSummaryOnly} (${s.apps.length})',
    };
