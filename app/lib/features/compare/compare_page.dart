import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../app/providers.dart';
import '../../app/routes.dart';
import '../../core/contracts/contracts.dart';
import '../../l10n/app_localizations.dart';
import '../common/core_ui.dart';

typedef VersionPair = ({String from, String to});

/// Exact, deterministic diff between two versions (`cv_compare`).
final comparisonProvider = FutureProvider.autoDispose
    .family<VersionComparison, VersionPair>((ref, pair) async {
      await ref.watch(coreSessionProvider.future);
      ref.watch(coreStateChangesProvider);
      return ref.read(coreServiceProvider).compare(pair.from, pair.to);
    });

/// Route `/compare?from=&to=` (CV-08): exact diff between two versions, with
/// per-file restore and an entry point to the opt-in AI review (CV-13).
class ComparePage extends ConsumerWidget {
  const ComparePage({
    super.key,
    required this.fromVersionId,
    required this.toVersionId,
  });

  final String fromVersionId;
  final String toVersionId;

  String _versionName(HistorySnapshot? h, String id) {
    final v = h?.versionById(id);
    if (v == null) return shortId(id);
    return v.label ?? (v.isRoot ? 'Workspace created' : shortId(id));
  }

  Future<void> _restoreFile(
    BuildContext context,
    WidgetRef ref,
    FileChange f,
    String versionId,
  ) async {
    final ok = await confirmAction(
      context,
      title: 'Restore ${f.oldPath ?? f.path}?',
      message:
          'The file goes back to how it was in the older version. '
          'This is a new, undoable operation.',
      confirm: 'Restore',
    );
    if (!ok || !context.mounted) return;
    await runCoreAction(
      context,
      () => ref
          .read(coreServiceProvider)
          .restore(versionId, path: f.oldPath ?? f.path),
      success: 'Restored ${f.oldPath ?? f.path}',
    );
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context);
    final pair = (from: fromVersionId, to: toVersionId);
    final cmp = ref.watch(comparisonProvider(pair));
    final history = ref.watch(historyProvider).value;
    final aiEnabled = ref.watch(aiReviewConsentProvider);
    return Scaffold(
      appBar: AppBar(
        title: Text(l10n.titleCompare),
        actions: [
          IconButton(
            tooltip: 'Swap',
            icon: const Icon(Icons.swap_horiz),
            onPressed: () => context.pushReplacement(
              AppRoutes.compare(toVersionId, fromVersionId),
            ),
          ),
          TextButton.icon(
            key: const Key('ai-review'),
            onPressed: () {
              if (!aiEnabled) {
                showMessage(
                  context,
                  'AI review is off. Turn it on in Settings to use it.',
                );
                return;
              }
              context.push(AppRoutes.review(fromVersionId, toVersionId));
            },
            icon: const Icon(Icons.auto_awesome_outlined),
            label: const Text('AI review'),
          ),
        ],
      ),
      body: Column(
        children: [
          ListTile(
            dense: true,
            leading: const Icon(Icons.compare_arrows),
            title: Text(
              '${_versionName(history, fromVersionId)}  →  '
              '${_versionName(history, toVersionId)}',
            ),
            subtitle: cmp.value?.commonAncestorId == null
                ? null
                : Text(
                    'Common ancestor: '
                    '${_versionName(history, cmp.value!.commonAncestorId!)}',
                  ),
          ),
          const Divider(height: 1),
          Expanded(
            child: AsyncBody<VersionComparison>(
              value: cmp,
              onRetry: () => ref.invalidate(comparisonProvider(pair)),
              builder: (c) {
                final changed = c.changedFiles.toList();
                if (changed.isEmpty) {
                  return const EmptyState(
                    icon: Icons.check_circle_outline,
                    title: 'No differences',
                    message: 'Both versions have identical files.',
                  );
                }
                return ListView(
                  padding: const EdgeInsets.only(bottom: 24),
                  children: [
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
                      child: Text(_summary(changed)),
                    ),
                    for (final f in changed)
                      FileDiffCard(
                        change: f,
                        onRestore: f.status == FileStatus.added
                            ? null
                            : () =>
                                  _restoreFile(context, ref, f, fromVersionId),
                      ),
                  ],
                );
              },
            ),
          ),
        ],
      ),
    );
  }

  static String _summary(List<FileChange> files) {
    final counts = <FileStatus, int>{};
    for (final f in files) {
      counts[f.status] = (counts[f.status] ?? 0) + 1;
    }
    return [for (final e in counts.entries) '${e.value} ${e.key.name}']
        .join(' · ');
  }
}

/// One file of a comparison with its hunks.
class FileDiffCard extends StatelessWidget {
  const FileDiffCard({super.key, required this.change, this.onRestore});

  final FileChange change;
  final VoidCallback? onRestore;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final (label, color) = statusStyle(change.status, theme.colorScheme);
    final hunks = change.hunks;
    return Card(
      margin: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
      clipBehavior: Clip.antiAlias,
      child: ExpansionTile(
        initiallyExpanded: (hunks?.length ?? 0) <= 3,
        leading: Container(
          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
          decoration: BoxDecoration(
            color: color.withValues(alpha: 0.15),
            borderRadius: BorderRadius.circular(6),
          ),
          child: Text(
            label,
            style: theme.textTheme.labelSmall?.copyWith(color: color),
          ),
        ),
        title: Text(
          change.oldPath != null && change.oldPath != change.path
              ? '${change.oldPath} → ${change.path}'
              : change.path,
          style: theme.textTheme.bodyMedium,
        ),
        trailing: onRestore == null
            ? null
            : IconButton(
                tooltip: 'Restore the older version of this file',
                icon: const Icon(Icons.restore),
                onPressed: onRestore,
              ),
        children: [
          if (change.isBinary)
            const Padding(
              padding: EdgeInsets.all(12),
              child: Text('Binary file changed.'),
            )
          else if (hunks == null)
            const Padding(
              padding: EdgeInsets.all(12),
              child: Text(
                'Line diff not available (content not on this device or '
                'the file is very large).',
              ),
            )
          else if (hunks.isEmpty)
            const Padding(
              padding: EdgeInsets.all(12),
              child: Text('No line changes (empty file or rename only).'),
            )
          else
            for (final h in hunks) DiffHunkView(hunk: h),
        ],
      ),
    );
  }
}

(String, Color) statusStyle(FileStatus s, ColorScheme scheme) => switch (s) {
  FileStatus.added => ('added', Colors.green.shade700),
  FileStatus.removed => ('removed', scheme.error),
  FileStatus.modified => ('modified', Colors.orange.shade800),
  FileStatus.renamed => ('renamed', scheme.tertiary),
  FileStatus.unchanged => ('same', scheme.outline),
};

/// Renders one unified-diff hunk with line numbers and +/- coloring.
/// Tolerates git-style `\ No newline at end of file` lines.
class DiffHunkView extends StatelessWidget {
  const DiffHunkView({super.key, required this.hunk});

  final DiffHunk hunk;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final mono = theme.textTheme.bodySmall?.copyWith(
      fontFamily: 'monospace',
      height: 1.35,
    );
    final added = Colors.green.withValues(alpha: 0.16);
    final removed = theme.colorScheme.error.withValues(alpha: 0.14);
    var oldNo = hunk.oldStart;
    var newNo = hunk.newStart;
    final rows = <Widget>[
      Container(
        width: double.infinity,
        color: theme.colorScheme.surfaceContainerHighest,
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
        child: Text(
          '@@ -${hunk.oldStart},${hunk.oldLines} '
          '+${hunk.newStart},${hunk.newLines} @@',
          style: mono?.copyWith(color: theme.colorScheme.onSurfaceVariant),
        ),
      ),
    ];
    for (final line in hunk.lines) {
      final kind = line.isEmpty ? ' ' : line[0];
      final text = line.isEmpty ? '' : line.substring(1);
      String left = '', right = '';
      Color? bg;
      switch (kind) {
        case '+':
          right = '${newNo++}';
          bg = added;
        case '-':
          left = '${oldNo++}';
          bg = removed;
        case r'\':
          rows.add(
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 8),
              child: Text(
                line,
                style: mono?.copyWith(fontStyle: FontStyle.italic),
              ),
            ),
          );
          continue;
        default:
          left = '${oldNo++}';
          right = '${newNo++}';
      }
      rows.add(
        Container(
          color: bg,
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              SizedBox(
                width: 40,
                child: Text(left, textAlign: TextAlign.right, style: mono),
              ),
              SizedBox(
                width: 40,
                child: Text(right, textAlign: TextAlign.right, style: mono),
              ),
              SizedBox(
                width: 18,
                child: Text(kind == ' ' ? '' : kind, style: mono),
              ),
              Expanded(child: Text(text, style: mono, softWrap: true)),
            ],
          ),
        ),
      );
    }
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: rows);
  }
}
