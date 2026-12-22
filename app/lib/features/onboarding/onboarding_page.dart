import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../app/providers.dart';
import '../../app/routes.dart';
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
    if (_busy) return;
    final l10n = AppLocalizations.of(context);
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final path = await pick();
      if (!mounted) return;
      if (path == null || path.trim().isEmpty) {
        setState(() => _error = l10n.onboardingNoSelection);
        return;
      }
      await ref.read(workspaceRootProvider.notifier).select(path);
      if (!mounted) return;
      if (ref.read(onboardingDoneProvider)) {
        context.go(AppRoutes.workspace);
      } else {
        await ref.read(onboardingDoneProvider.notifier).complete();
      }
    } on Object {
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
    final changing = ref.watch(onboardingDoneProvider);
    final saved = ref.watch(workspaceRootProvider);
    final resume = !changing && saved != null && saved.isNotEmpty;
    return Scaffold(
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 560),
            child: ListView(
              padding: const EdgeInsets.all(24),
              children: [
                Icon(Icons.history, size: 48, color: theme.colorScheme.primary),
                const SizedBox(height: 16),
                Text(
                  changing ? 'Choose a folder' : l10n.onboardingTitle,
                  style: theme.textTheme.headlineMedium,
                ),
                const SizedBox(height: 12),
                Text(
                  'Save file versions, compare changes and restore an earlier copy.',
                  style: theme.textTheme.bodyLarge,
                ),
                const SizedBox(height: 16),
                Text(
                  resume ? 'Continue with your saved folder: $saved' : 'Add files to the ChronoVault folder. Only that folder is tracked.',
                ),
                const SizedBox(height: 8),
                const Text('Work offline. Turn on sync whenever you’re ready.'),
                const SizedBox(height: 24),
                FilledButton(
                  key: const Key('start-local'),
                  onPressed: _busy
                      ? null
                      : () => _choose(
                          resume ? () async => saved : picker.defaultWorkspace,
                        ),
                  child: Text(
                    _busy
                        ? 'Opening folder…'
                        : changing
                        ? l10n.onboardingUseAppFolder
                        : resume
                        ? 'Continue'
                        : 'Get started',
                  ),
                ),
                if (_busy) const LinearProgressIndicator(),
                if (picker.canPickFolder)
                  TextButton(
                    onPressed: _busy ? null : () => _choose(picker.pickFolder),
                    child: const Text('Choose another folder'),
                  ),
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
