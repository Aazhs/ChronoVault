import 'dart:async';

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../app/providers.dart';
import '../../core/contracts/contracts.dart';
import '../../core/core_service.dart';
import '../../cloud/cloud_models.dart';

/// User-facing text for any error thrown by the core or the cloud layer.
String describeError(Object error) {
  if (error is CoreException) {
    return switch (error.code) {
      CoreErrorCode.conflict =>
        'This would overwrite changes that are not recorded yet. '
            'Save or restore those files first, then try again.',
      CoreErrorCode.stackUnderflow => 'Nothing to undo or redo.',
      _ => error.userMessage,
    };
  }
  if (error is CloudException) {
    return error.offline
        ? "You're offline. Connect to the internet and try again."
        : error.message;
  }
  return 'Something went wrong. Please try again.';
}

void showMessage(BuildContext context, String message, {bool error = false}) {
  final messenger = ScaffoldMessenger.maybeOf(context);
  if (messenger == null) return;
  final scheme = Theme.of(context).colorScheme;
  messenger
    ..hideCurrentSnackBar()
    ..showSnackBar(
      SnackBar(
        content: Text(message),
        backgroundColor: error ? scheme.errorContainer : null,
        behavior: SnackBarBehavior.floating,
      ),
    );
}

/// Runs a core action and reports failures as a snackbar. Cancellation is
/// silent. Returns the result, or null on failure.
Future<T?> runCoreAction<T>(
  BuildContext context,
  Future<T> Function() action, {
  String? success,
}) async {
  try {
    final result = await action();
    if (success != null && context.mounted) showMessage(context, success);
    return result;
  } on CoreException catch (e) {
    if (!e.isCancelled && context.mounted) {
      showMessage(context, describeError(e), error: true);
    }
  } on Object catch (e) {
    if (context.mounted) showMessage(context, describeError(e), error: true);
  }
  return null;
}

/// Runs a long, cancellable core call behind a modal progress dialog that
/// shows the native progress events and a Cancel button.
Future<T?> runWithProgress<T>(
  BuildContext context, {
  required String title,
  required Future<T> Function(CancelToken cancel, ProgressCallback onProgress)
  action,
  String? success,
}) async {
  final cancel = CancelToken();
  final progress = ValueNotifier<ProgressEvent?>(null);
  final navigator = Navigator.of(context, rootNavigator: true);
  var dialogOpen = true;
  unawaited(
    showDialog<void>(
      context: context,
      barrierDismissible: false,
      useRootNavigator: true,
      builder: (_) => _ProgressDialog(
        title: title,
        progress: progress,
        onCancel: cancel.cancel,
      ),
    ).whenComplete(() => dialogOpen = false),
  );
  try {
    return await runCoreAction<T>(
      context,
      () => action(cancel, (e) => progress.value = e),
      success: success,
    );
  } finally {
    if (dialogOpen) navigator.pop();
    progress.dispose();
  }
}

class _ProgressDialog extends StatelessWidget {
  const _ProgressDialog({
    required this.title,
    required this.progress,
    required this.onCancel,
  });

  final String title;
  final ValueListenable<ProgressEvent?> progress;
  final VoidCallback onCancel;

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: Text(title),
    content: ValueListenableBuilder<ProgressEvent?>(
      valueListenable: progress,
      builder: (context, e, _) => Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          LinearProgressIndicator(value: e?.fraction),
          const SizedBox(height: 12),
          Text(
            e == null
                ? 'Starting…'
                : e.total > 0
                ? '${_phase(e.phase)} ${e.done} of ${e.total}'
                : _phase(e.phase),
          ),
        ],
      ),
    ),
    actions: [TextButton(onPressed: onCancel, child: const Text('Cancel'))],
  );

  static String _phase(String phase) => switch (phase) {
    'scan' => 'Scanning',
    'hash' => 'Hashing',
    'restore' => 'Restoring',
    _ => phase,
  };
}

/// Shows loading / error (with retry) / data for an [AsyncValue].
class AsyncBody<T> extends StatelessWidget {
  const AsyncBody({
    super.key,
    required this.value,
    required this.builder,
    this.onRetry,
  });

  final AsyncValue<T> value;
  final Widget Function(T data) builder;
  final VoidCallback? onRetry;

  @override
  Widget build(BuildContext context) => value.when(
    data: builder,
    loading: () => const Center(child: CircularProgressIndicator()),
    error: (e, _) => ErrorState(message: describeError(e), onRetry: onRetry),
  );
}

class ErrorState extends StatelessWidget {
  const ErrorState({super.key, required this.message, this.onRetry});
  final String message;
  final VoidCallback? onRetry;

  @override
  Widget build(BuildContext context) => Center(
    child: Padding(
      padding: const EdgeInsets.all(24),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            Icons.error_outline,
            size: 48,
            color: Theme.of(context).colorScheme.error,
          ),
          const SizedBox(height: 12),
          Text(message, textAlign: TextAlign.center),
          if (onRetry != null) ...[
            const SizedBox(height: 12),
            OutlinedButton(onPressed: onRetry, child: const Text('Try again')),
          ],
        ],
      ),
    ),
  );
}

class EmptyState extends StatelessWidget {
  const EmptyState({
    super.key,
    required this.icon,
    required this.title,
    this.message,
    this.action,
  });

  final IconData icon;
  final String title;
  final String? message;
  final Widget? action;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 56, color: theme.colorScheme.outline),
            const SizedBox(height: 12),
            Text(title, style: theme.textTheme.titleMedium),
            if (message != null) ...[
              const SizedBox(height: 4),
              Text(
                message!,
                textAlign: TextAlign.center,
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
            ],
            if (action != null) ...[const SizedBox(height: 16), action!],
          ],
        ),
      ),
    );
  }
}

/// Undo/redo toolbar buttons backed by the core's stacks, with tooltips that
/// name the operation they would revert.
class UndoRedoButtons extends ConsumerWidget {
  const UndoRedoButtons({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final stacks = ref.watch(stackStateProvider).value;
    final core = ref.read(coreServiceProvider);
    final undoTop = stacks?.undo.firstOrNull;
    final redoTop = stacks?.redo.firstOrNull;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        IconButton(
          key: const Key('undo'),
          icon: const Icon(Icons.undo),
          tooltip: undoTop == null
              ? 'Undo'
              : 'Undo ${describeSummary(undoTop)}',
          onPressed: stacks?.canUndo == true
              ? () => runCoreAction(context, core.undo)
              : null,
        ),
        IconButton(
          key: const Key('redo'),
          icon: const Icon(Icons.redo),
          tooltip: redoTop == null
              ? 'Redo'
              : 'Redo ${describeSummary(redoTop)}',
          onPressed: stacks?.canRedo == true
              ? () => runCoreAction(context, core.redo)
              : null,
        ),
      ],
    );
  }
}

String describeSummary(OperationSummary s) => switch (s.kind) {
  OperationKind.rename ||
  OperationKind.move => '${s.kind.name} ${s.path} → ${s.newPath}',
  _ => '${s.kind.name} ${s.path}',
};

IconData iconForKind(OperationKind kind) => switch (kind) {
  OperationKind.create => Icons.note_add_outlined,
  OperationKind.edit => Icons.edit_outlined,
  OperationKind.rename => Icons.drive_file_rename_outline,
  OperationKind.move => Icons.drive_file_move_outline,
  OperationKind.delete => Icons.delete_outline,
  OperationKind.restore => Icons.restore,
};

/// App-wide keyboard shortcuts (CV-12): Cmd/Ctrl+Z undo, Cmd/Ctrl+Shift+Z and
/// Ctrl+Y redo.
class CoreShortcuts extends ConsumerWidget {
  const CoreShortcuts({super.key, required this.child});
  final Widget child;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    Future<void> undo() async {
      final core = ref.read(coreServiceProvider);
      if (!core.isOpen) return;
      await runCoreAction(context, core.undo);
    }

    Future<void> redo() async {
      final core = ref.read(coreServiceProvider);
      if (!core.isOpen) return;
      await runCoreAction(context, core.redo);
    }

    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.keyZ, meta: true): undo,
        const SingleActivator(LogicalKeyboardKey.keyZ, control: true): undo,
        const SingleActivator(LogicalKeyboardKey.keyZ, meta: true, shift: true):
            redo,
        const SingleActivator(
          LogicalKeyboardKey.keyZ,
          control: true,
          shift: true,
        ): redo,
        const SingleActivator(LogicalKeyboardKey.keyY, control: true): redo,
      },
      child: Focus(autofocus: true, child: child),
    );
  }
}

/// Short relative time such as "just now", "5 min ago", "yesterday".
String relativeTime(DateTime t, {DateTime? now}) {
  final d = (now ?? DateTime.now()).toUtc().difference(t.toUtc());
  if (d.inSeconds < 45) return 'just now';
  if (d.inMinutes < 60) return '${d.inMinutes} min ago';
  if (d.inHours < 24) return '${d.inHours} h ago';
  if (d.inDays == 1) return 'yesterday';
  if (d.inDays < 30) return '${d.inDays} days ago';
  final l = t.toLocal();
  return '${l.year}-${_two(l.month)}-${_two(l.day)}';
}

String _two(int v) => v.toString().padLeft(2, '0');

String shortId(String id) => id.length <= 8 ? id : id.substring(0, 8);

String formatBytes(int bytes) {
  if (bytes < 1024) return '$bytes B';
  if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(1)} KB';
  if (bytes < 1024 * 1024 * 1024) {
    return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
  }
  return '${(bytes / (1024 * 1024 * 1024)).toStringAsFixed(2)} GB';
}

/// Asks for a single line of text. Returns null on cancel.
Future<String?> promptText(
  BuildContext context, {
  required String title,
  String? label,
  String initial = '',
  String confirm = 'OK',
  String? Function(String value)? validate,
}) => showDialog<String>(
  context: context,
  builder: (_) => _PromptDialog(
    title: title,
    label: label,
    initial: initial,
    confirm: confirm,
    validate: validate,
  ),
);

/// Owns its controller, so it stays alive through the closing animation and
/// is disposed only when the dialog unmounts.
class _PromptDialog extends StatefulWidget {
  const _PromptDialog({
    required this.title,
    required this.label,
    required this.initial,
    required this.confirm,
    required this.validate,
  });

  final String title;
  final String? label;
  final String initial;
  final String confirm;
  final String? Function(String value)? validate;

  @override
  State<_PromptDialog> createState() => _PromptDialogState();
}

class _PromptDialogState extends State<_PromptDialog> {
  late final _controller = TextEditingController(text: widget.initial);
  String? _error;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _submit() {
    final v = _controller.text.trim();
    final e = widget.validate?.call(v);
    if (e != null) {
      setState(() => _error = e);
      return;
    }
    Navigator.of(context).pop(v);
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: Text(widget.title),
    content: TextField(
      controller: _controller,
      autofocus: true,
      decoration: InputDecoration(labelText: widget.label, errorText: _error),
      onSubmitted: (_) => _submit(),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.of(context).pop(),
        child: const Text('Cancel'),
      ),
      FilledButton(onPressed: _submit, child: Text(widget.confirm)),
    ],
  );
}

Future<bool> confirmAction(
  BuildContext context, {
  required String title,
  required String message,
  String confirm = 'Continue',
  bool destructive = false,
}) async {
  final scheme = Theme.of(context).colorScheme;
  final ok = await showDialog<bool>(
    context: context,
    builder: (context) => AlertDialog(
      title: Text(title),
      content: Text(message),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(false),
          child: const Text('Cancel'),
        ),
        FilledButton(
          style: destructive
              ? FilledButton.styleFrom(
                  backgroundColor: scheme.error,
                  foregroundColor: scheme.onError,
                )
              : null,
          onPressed: () => Navigator.of(context).pop(true),
          child: Text(confirm),
        ),
      ],
    ),
  );
  return ok ?? false;
}

/// Validates a workspace-relative path typed by the user (same rules as the
/// core). Returns an error message or null.
String? validateRelativePath(String v) {
  if (v.isEmpty) return 'Enter a file name';
  if (v.startsWith('/') || v.contains(r'\')) {
    return 'Use a path inside the workspace, like notes/today.md';
  }
  if (v.split('/').any((s) => s.isEmpty || s == '.' || s == '..')) {
    return 'Path segments cannot be empty, "." or ".."';
  }
  return null;
}
