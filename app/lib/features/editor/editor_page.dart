import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../app/providers.dart';
import '../../app/routes.dart';
import '../../core/contracts/contracts.dart';
import '../common/core_ui.dart';

/// Route `/workspace/file?path=` (CV-08): a plain-text editor. Saving records
/// one `edit` operation, so every save is a version that undo can revert.
class EditorPage extends ConsumerStatefulWidget {
  const EditorPage({super.key, required this.path});

  final String path;

  @override
  ConsumerState<EditorPage> createState() => _EditorPageState();
}

class _EditorPageState extends ConsumerState<EditorPage> {
  final _controller = TextEditingController();
  String? _saved;
  Object? _error;
  bool _binary = false;
  bool _loading = true;
  bool _saving = false;

  bool get _dirty => _saved != null && _controller.text != _saved;

  @override
  void initState() {
    super.initState();
    _controller.addListener(() => setState(() {}));
    _load();
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      await ref.read(coreSessionProvider.future);
      final bytes = await ref.read(coreServiceProvider).readFile(widget.path);
      final String text;
      try {
        text = utf8.decode(bytes);
      } on FormatException {
        setState(() {
          _binary = true;
          _loading = false;
        });
        return;
      }
      _saved = text;
      _controller.text = text;
      setState(() => _loading = false);
    } on Object catch (e) {
      setState(() {
        _error = e;
        _loading = false;
      });
    }
  }

  Future<void> _save() async {
    if (!_dirty || _saving) return;
    setState(() => _saving = true);
    final text = _controller.text;
    final r = await runCoreAction(
      context,
      () => ref
          .read(coreServiceProvider)
          .execute(OperationRequest.edit(widget.path, text)),
      success: 'Saved a new version',
    );
    if (!mounted) return;
    setState(() {
      _saving = false;
      if (r != null) _saved = text;
    });
  }

  Future<bool> _confirmDiscard() async {
    if (!_dirty) return true;
    return confirmAction(
      context,
      title: 'Discard unsaved changes?',
      message: 'Your edits since the last save will be lost.',
      confirm: 'Discard',
      destructive: true,
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return PopScope(
      canPop: !_dirty,
      onPopInvokedWithResult: (didPop, _) async {
        if (didPop) return;
        if (await _confirmDiscard() && context.mounted) {
          _saved = _controller.text;
          context.pop();
        }
      },
      child: CallbackShortcuts(
        bindings: {
          const SingleActivator(LogicalKeyboardKey.keyS, meta: true): _save,
          const SingleActivator(LogicalKeyboardKey.keyS, control: true): _save,
        },
        child: Scaffold(
          appBar: AppBar(
            title: Text(
              _dirty ? '${widget.path} •' : widget.path,
              overflow: TextOverflow.ellipsis,
            ),
            actions: [
              IconButton(
                tooltip: 'Time travel',
                icon: const Icon(Icons.history_toggle_off),
                onPressed: () =>
                    context.push(AppRoutes.fileHistory(widget.path)),
              ),
              IconButton(
                tooltip: 'Revert unsaved changes',
                icon: const Icon(Icons.settings_backup_restore),
                onPressed: _dirty
                    ? () => _controller.text = _saved ?? ''
                    : null,
              ),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 8),
                child: FilledButton.icon(
                  key: const Key('save'),
                  onPressed: _dirty && !_saving ? _save : null,
                  icon: _saving
                      ? const SizedBox.square(
                          dimension: 16,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.save_outlined),
                  label: const Text('Save'),
                ),
              ),
            ],
          ),
          body: _loading
              ? const Center(child: CircularProgressIndicator())
              : _error != null
              ? ErrorState(message: describeError(_error!), onRetry: _load)
              : _binary
              ? const EmptyState(
                  icon: Icons.insert_drive_file_outlined,
                  title: 'Binary file',
                  message:
                      'This file is not text, so it can’t be edited here. '
                      'Its history and restore still work.',
                )
              : Padding(
                  padding: const EdgeInsets.all(12),
                  child: TextField(
                    key: const Key('editor-field'),
                    controller: _controller,
                    expands: true,
                    maxLines: null,
                    minLines: null,
                    textAlignVertical: TextAlignVertical.top,
                    style: theme.textTheme.bodyMedium?.copyWith(
                      fontFamily: 'monospace',
                      height: 1.4,
                    ),
                    decoration: const InputDecoration(
                      border: OutlineInputBorder(),
                    ),
                  ),
                ),
        ),
      ),
    );
  }
}
