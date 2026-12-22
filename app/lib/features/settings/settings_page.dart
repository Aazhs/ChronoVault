import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../app/crash_reporting.dart';
import '../../app/app_update.dart';
import '../../app/providers.dart';
import '../../app/routes.dart';
import '../../app/workspace_capture.dart';
import '../../core/prefs/app_preferences.dart';
import '../../cloud/cloud_providers.dart';
import '../../core/factory/core_factory.dart';
import '../../l10n/app_localizations.dart';
import '../common/core_ui.dart';

final _logPathProvider = FutureProvider<String?>((ref) async {
  final reporter = ref.watch(crashReporterProvider);
  return reporter is LocalLogCrashReporter ? await reporter.logPath() : null;
});

/// Workspace, account and device preferences for the current installation.
class SettingsPage extends ConsumerStatefulWidget {
  const SettingsPage({super.key});

  @override
  ConsumerState<SettingsPage> createState() => _SettingsPageState();
}

class _SettingsPageState extends ConsumerState<SettingsPage> {
  Future<void> _verify() async {
    final result = await runCoreAction(
      context,
      ref.read(coreServiceProvider).verify,
    );
    if (mounted && result != null) {
      showMessage(
        context,
        'History verified. ${result.versions} versions and ${result.operations} operations checked.',
      );
    }
  }

  Future<void> _setAutoSync(bool value) async {
    await runCoreAction(context, () async {
      await ref.read(preferencesProvider).setAutoSync(value);
      if (!mounted) return;
      ref.invalidate(syncControllerProvider);
      setState(() {});
    });
  }

  @override
  Widget build(BuildContext context) {
    final selection = ref.watch(coreSelectionProvider);
    final user = ref.watch(cloudUserProvider).value;
    final logPath = ref.watch(_logPathProvider).value;
    final ready = ref.watch(coreSessionProvider).value == true;
    Widget heading(String text) => Semantics(
      header: true,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 20, 16, 4),
        child: Text(
          text,
          style: Theme.of(context).textTheme.titleMedium
              ?.copyWith(color: Theme.of(context).colorScheme.primary),
        ),
      ),
    );
    final l10n = AppLocalizations.of(context);
    final mode = ref.watch(themeModeProvider);
    final consent = ref.watch(aiReviewConsentProvider);
    return Scaffold(
      appBar: AppBar(title: Text(l10n.titleSettings)),
      body: ListView(
        padding: const EdgeInsets.only(bottom: 24),
        children: [
          heading('Appearance'),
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
          heading('Workspace'),
          ListTile(
            title: const Text('Current folder'),
            subtitle: Text(
              ref.watch(workspaceRootProvider) ?? 'No folder selected',
            ),
          ),
          ListTile(
            title: const Text('Change workspace'),
            onTap: () => context.go(AppRoutes.onboardingRoute(change: true)),
          ),
          ListTile(
            title: const Text('Verify history integrity'),
            enabled: ready,
            onTap: ready ? _verify : null,
          ),
          const _CaptureSettings(),
          heading('Cloud'),
          if (user == null)
            ListTile(
              title: const Text('Sign in'),
              onTap: () => context.push(AppRoutes.signIn),
            )
          else
            ListTile(title: Text(user.email ?? 'Signed in')),
          SwitchListTile(
            title: const Text('Sync automatically'),
            subtitle: const Text(
              'Sync linked folders after changes and when you reconnect.',
            ),
            value: ref.watch(preferencesProvider).autoSync,
            onChanged: _setAutoSync,
          ),
          heading('Privacy & AI'),
          SwitchListTile(
            title: Text(l10n.settingsAiConsent),
            subtitle: Text(
              '${l10n.settingsAiConsentHint} '
              'Files likely to contain secrets, such as .env files and private keys, are never sent for AI review.',
            ),
            value: consent,
            onChanged: (v) => ref.read(aiReviewConsentProvider.notifier).set(v),
          ),
          heading('Diagnostics'),
          ListTile(
            title: Text(
              selection.backend == CoreBackend.native
                  ? 'Native core (libchronovault)'
                  : 'Demo core (in-memory)',
            ),
            subtitle: selection.reason == null ? null : Text(selection.reason!),
          ),
          if (logPath != null)
            ListTile(
              title: const Text('Local crash log'),
              subtitle: SelectableText(logPath),
            ),
          const _AppUpdateTile(),
          heading('Keyboard shortcuts'),
          const ListTile(title: Text('Undo'), subtitle: Text('Cmd/Ctrl+Z')),
          const ListTile(
            title: Text('Redo'),
            subtitle: Text('Cmd/Ctrl+Shift+Z or Ctrl+Y'),
          ),
          const ListTile(
            title: Text('Save in editor'),
            subtitle: Text('Cmd/Ctrl+S'),
          ),
          const ListTile(
            title: Text('Older or newer version in time travel'),
            subtitle: Text('Left and right arrow keys'),
          ),
        ],
      ),
    );
  }
}

class _AppUpdateTile extends StatefulWidget {
  const _AppUpdateTile();

  @override
  State<_AppUpdateTile> createState() => _AppUpdateTileState();
}

class _AppUpdateTileState extends State<_AppUpdateTile> {
  final _service = const AppUpdateService();
  AppUpdateInfo? _info;
  bool _checking = true;

  @override
  void initState() {
    super.initState();
    _check();
  }

  Future<void> _check() async {
    if (mounted) setState(() => _checking = true);
    final result = await _service.check();
    if (!mounted) return;
    setState(() {
      _info = result;
      _checking = false;
    });
  }

  @override
  Widget build(BuildContext context) {
    final info = _info;
    final title = info?.available == true
        ? 'Update available · v${info!.latest}'
        : 'App version · v${_service.currentVersion}';
    final subtitle = _checking
        ? 'Checking for updates…'
        : info == null
        ? 'Could not check right now. You can try again later.'
        : info.available
        ? 'Download the official release. Your files stay in place.'
        : info.newerRelease
        ? 'A newer release exists, but it is not installable for this device yet.'
        : 'You are up to date.';
    return ListTile(
      title: Text(title),
      subtitle: Text(subtitle),
      trailing: info?.available == true
          ? TextButton(
              onPressed: () =>
                  launchUrl(info!.url, mode: LaunchMode.externalApplication),
              child: const Text('Open release'),
            )
          : IconButton(
              tooltip: 'Check for updates',
              onPressed: _checking ? null : _check,
              icon: _checking
                  ? const SizedBox.square(
                      dimension: 18,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(Icons.refresh),
            ),
    );
  }
}

class _CaptureSettings extends ConsumerWidget {
  const _CaptureSettings();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final capture = ref.watch(workspaceCaptureProvider);
    final controller = ref.read(workspaceCaptureProvider.notifier);
    final l10n = AppLocalizations.of(context);
    final enabled = capture.preference != CapturePreference.off;
    final paused = capture.preference == CapturePreference.paused;
    final status = capture.status;
    return Column(
      children: [
        SwitchListTile(
          key: const Key('capture-toggle'),
          title: Text(l10n.captureTitle),
          subtitle: Text(
            capture.available ? l10n.captureHint : l10n.captureUnavailable,
          ),
          value: enabled,
          onChanged: capture.available
              ? (value) => controller.setPreference(
                  value ? CapturePreference.enabled : CapturePreference.off,
                )
              : null,
        ),
        if (capture.failed)
          ListTile(
            title: Text(l10n.captureFailed),
            trailing: TextButton(
              onPressed: controller.retry,
              child: Text(l10n.captureRetry),
            ),
          )
        else if (enabled && capture.available)
          ListTile(
            title: Text(
              paused || status.paused
                  ? l10n.capturePaused
                  : l10n.captureStatus(
                      status.captured,
                      status.pending,
                      status.skipped,
                      status.errors,
                    ),
            ),
            trailing: TextButton(
              onPressed: () => controller.setPreference(
                paused ? CapturePreference.enabled : CapturePreference.paused,
              ),
              child: Text(paused ? l10n.captureResume : l10n.capturePause),
            ),
          ),
      ],
    );
  }
}
