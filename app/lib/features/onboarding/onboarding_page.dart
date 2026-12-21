import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../app/providers.dart';
import '../../l10n/app_localizations.dart';

/// Route `/onboarding`: explains workspace-scoped access and lets the user
/// choose the workspace. Completing it persists the choice; the router guard
/// then forwards to `/workspace`.
class OnboardingPage extends ConsumerStatefulWidget {
  const OnboardingPage({super.key});

  @override
  ConsumerState<OnboardingPage> createState() => _OnboardingPageState();
}

class _OnboardingPageState extends ConsumerState<OnboardingPage> {
  String? _error;
  bool _busy = false;

  Future<void> _choose(Future<String?> Function() pick) async {
    final l10n = AppLocalizations.of(context);
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final path = await pick();
      if (!mounted) return;
      if (path == null) {
        setState(() => _error = l10n.onboardingNoSelection);
        return;
      }
      await ref.read(workspaceRootProvider.notifier).select(path);
      await ref.read(onboardingDoneProvider.notifier).complete();
    } on Exception {
      if (mounted) setState(() => _error = l10n.onboardingPickFailed);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final picker = ref.watch(workspacePickerProvider);
    final theme = Theme.of(context);
    return Scaffold(
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 560),
            child: ListView(
              padding: const EdgeInsets.all(24),
              children: [
                Icon(Icons.history, size: 64, color: theme.colorScheme.primary),
                const SizedBox(height: 16),
                Text(
                  l10n.onboardingTitle,
                  style: theme.textTheme.headlineMedium,
                ),
                const SizedBox(height: 8),
                Text(l10n.onboardingIntro, style: theme.textTheme.bodyLarge),
                const SizedBox(height: 24),
                _Point(
                  icon: Icons.folder_special_outlined,
                  title: l10n.onboardingScopeTitle,
                  body: l10n.onboardingScopeBody,
                ),
                _Point(
                  icon: Icons.cloud_off_outlined,
                  title: l10n.onboardingOfflineTitle,
                  body: l10n.onboardingOfflineBody,
                ),
                const SizedBox(height: 24),
                if (picker.canPickFolder)
                  FilledButton.icon(
                    onPressed: _busy ? null : () => _choose(picker.pickFolder),
                    icon: const Icon(Icons.folder_open),
                    label: Text(l10n.onboardingChooseFolder),
                  ),
                if (picker.canPickFolder) const SizedBox(height: 12),
                if (picker.canPickFolder)
                  OutlinedButton(
                    onPressed: _busy
                        ? null
                        : () => _choose(picker.defaultWorkspace),
                    child: Text(l10n.onboardingUseAppFolder),
                  )
                else ...[
                  FilledButton(
                    onPressed: _busy
                        ? null
                        : () => _choose(picker.defaultWorkspace),
                    child: Text(l10n.onboardingUseAppFolder),
                  ),
                  const SizedBox(height: 12),
                  Text(
                    l10n.onboardingIosNote,
                    style: theme.textTheme.bodySmall,
                  ),
                ],
                if (_error != null) ...[
                  const SizedBox(height: 12),
                  Text(
                    _error!,
                    style: TextStyle(color: theme.colorScheme.error),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _Point extends StatelessWidget {
  const _Point({required this.icon, required this.title, required this.body});

  final IconData icon;
  final String title;
  final String body;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.only(bottom: 16),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon),
          const SizedBox(width: 16),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(title, style: theme.textTheme.titleMedium),
                Text(body),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
