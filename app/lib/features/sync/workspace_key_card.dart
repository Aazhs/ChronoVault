import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../cloud/cloud_providers.dart';
import '../../l10n/app_localizations.dart';
import '../common/core_ui.dart';

/// Recovery material is shown only on request. Never copy it automatically
/// into a platform clipboard, route argument, notification or preference.
class WorkspaceKeyCard extends ConsumerStatefulWidget {
  const WorkspaceKeyCard({super.key});

  @override
  ConsumerState<WorkspaceKeyCard> createState() => _WorkspaceKeyCardState();
}

class _WorkspaceKeyCardState extends ConsumerState<WorkspaceKeyCard>
    with WidgetsBindingObserver {
  final _input = TextEditingController();
  bool _importing = false;
  bool _visible = false;
  bool _busy = false;
  Timer? _hideTimer;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _hideTimer?.cancel();
    _input.dispose();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed && _visible) _hide();
  }

  void _hide() {
    _hideTimer?.cancel();
    _input.clear();
    setState(() {
      _visible = false;
      _importing = false;
    });
  }

  Future<void> _unlock({bool import = false}) async {
    final keys = ref.read(workspaceKeyProvider.notifier);
    final l10n = AppLocalizations.of(context);
    setState(() => _busy = true);
    try {
      if (import) {
        await keys.importRecovery(_input.text);
      } else {
        await keys.unlock();
      }
      if (mounted) _hide();
    } on Object {
      if (mounted) {
        showMessage(
          context,
          import ? l10n.keyInvalid : l10n.keyUnavailable,
          error: true,
        );
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final phase = ref.watch(workspaceKeyProvider);
    final keys = ref.read(workspaceKeyProvider.notifier);
    final unlocked = phase == WorkspaceKeyPhase.unlocked;
    final needsKey = phase == WorkspaceKeyPhase.needsRecovery;
    if (!unlocked && !needsKey && !_importing) {
      return Card(
        margin: const EdgeInsets.all(12),
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'Sync is paused',
                style: Theme.of(context).textTheme.titleMedium,
              ),
              const SizedBox(height: 8),
              const Text(
                'Unlock encrypted sync to continue. Your local files are still available.',
              ),
              const SizedBox(height: 12),
              FilledButton(
                onPressed: _busy ? null : () => _unlock(),
                child: Text(_busy ? 'Unlocking…' : l10n.keyUnlock),
              ),
              TextButton(
                onPressed: _busy
                    ? null
                    : () => setState(() => _importing = true),
                child: const Text('Trouble unlocking?'),
              ),
            ],
          ),
        ),
      );
    }
    final title = unlocked
        ? l10n.keyUnlocked
        : needsKey
        ? l10n.keyNeeded
        : l10n.keyLocked;
    return Card(
      margin: const EdgeInsets.fromLTRB(12, 12, 12, 0),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(unlocked ? Icons.lock_open : Icons.lock_outline),
                const SizedBox(width: 12),
                Expanded(
                  child: Text(
                    title,
                    style: Theme.of(context).textTheme.titleMedium,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 8),
            Text(
              unlocked
                  ? l10n.keyDetails(
                      keys.metadata.id.substring(5, 13),
                      keys.metadata.generation,
                    )
                  : l10n.keyLockedBody,
            ),
            const SizedBox(height: 8),
            Text(l10n.keyWarning),
            if (unlocked && _visible) ...[
              const SizedBox(height: 12),
              SelectableText(
                keys.exportRecovery(),
                key: const Key('recovery-code'),
              ),
            ],
            if (!unlocked && _importing)
              Padding(
                padding: const EdgeInsets.only(top: 12),
                child: TextField(
                  key: const Key('recovery-input'),
                  controller: _input,
                  obscureText: true,
                  autocorrect: false,
                  enableSuggestions: false,
                  enableIMEPersonalizedLearning: false,
                  enabled: !_busy,
                  decoration: InputDecoration(labelText: l10n.keyLabel),
                ),
              ),
            const SizedBox(height: 12),
            if (_busy) const LinearProgressIndicator(),
            Wrap(
              spacing: 8,
              runSpacing: 4,
              children: [
                if (unlocked) ...[
                  FilledButton.tonal(
                    onPressed: _visible
                        ? _hide
                        : () {
                            setState(() => _visible = true);
                            _hideTimer = Timer(
                              const Duration(minutes: 1),
                              _hide,
                            );
                          },
                    child: Text(_visible ? l10n.keyHide : l10n.keyExport),
                  ),
                  TextButton(
                    onPressed: () {
                      _hide();
                      keys.lock();
                    },
                    child: Text(l10n.keyLock),
                  ),
                ] else if (_importing) ...[
                  FilledButton(
                    onPressed: _busy ? null : () => _unlock(import: true),
                    child: Text(l10n.keySave),
                  ),
                  TextButton(
                    onPressed: _busy ? null : _hide,
                    child: Text(l10n.keyCancel),
                  ),
                ] else ...[
                  FilledButton(
                    onPressed: _busy
                        ? null
                        : () => setState(() => _importing = true),
                    child: Text(l10n.keyImport),
                  ),
                ],
                if (!unlocked)
                  TextButton(
                    onPressed: _busy
                        ? null
                        : () async {
                            final ok = await confirmAction(
                              context,
                              title: l10n.keyStop,
                              message: l10n.keyStopPrompt,
                              confirm: l10n.keyStop,
                            );
                            if (ok && mounted) {
                              await ref
                                  .read(syncControllerProvider.notifier)
                                  .unlink();
                            }
                          },
                    child: Text(l10n.keyStop),
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
