import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../app/providers.dart';
import '../../l10n/app_localizations.dart';

/// Route `/settings`. Minimal working example of the preference providers;
/// CV-12 owns the full settings experience.
class SettingsPage extends ConsumerWidget {
  const SettingsPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context);
    final mode = ref.watch(themeModeProvider);
    final consent = ref.watch(aiReviewConsentProvider);
    return Scaffold(
      appBar: AppBar(title: Text(l10n.titleSettings)),
      body: ListView(
        children: [
          ListTile(
            title: Text(l10n.settingsTheme),
            subtitle: SegmentedButton<ThemeMode>(
              segments: [
                ButtonSegment(
                  value: ThemeMode.system,
                  label: Text(l10n.settingsThemeSystem),
                ),
                ButtonSegment(
                  value: ThemeMode.light,
                  label: Text(l10n.settingsThemeLight),
                ),
                ButtonSegment(
                  value: ThemeMode.dark,
                  label: Text(l10n.settingsThemeDark),
                ),
              ],
              selected: {mode},
              onSelectionChanged: (s) =>
                  ref.read(themeModeProvider.notifier).set(s.first),
            ),
          ),
          SwitchListTile(
            title: Text(l10n.settingsAiConsent),
            subtitle: Text(l10n.settingsAiConsentHint),
            value: consent,
            onChanged: (v) => ref.read(aiReviewConsentProvider.notifier).set(v),
          ),
        ],
      ),
    );
  }
}
