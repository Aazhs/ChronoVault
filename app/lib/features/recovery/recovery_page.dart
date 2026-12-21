import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../app/providers.dart';
import '../../app/routes.dart';
import '../../core/contracts/contracts.dart';
import '../../l10n/app_localizations.dart';
import '../common/core_ui.dart';

/// A file that exists in an earlier version but not in the current one.
class DeletedFile {
  const DeletedFile({required this.path, required this.lastVersion});
  final String path;

  /// Newest version on the current line that still had the file.
  final Version lastVersion;
}

/// How many ancestors of head the recovery scan looks at.
const recoveryScanDepth = 40;

/// The current version's first-parent chain, newest first (head excluded).
List<Version> ancestorsOf(HistorySnapshot h, {int limit = recoveryScanDepth}) {
  final out = <Version>[];
  var cur = h.versionById(h.head)?.firstParentId;
  while (cur != null && out.length < limit) {
    final v = h.versionById(cur);
    if (v == null) break;
    out.add(v);
    cur = v.firstParentId;
  }
  return out;
}

/// Files deleted on the current line, found with exact `cv_compare` calls
/// against recent ancestors (no label parsing).
final deletedFilesProvider = FutureProvider.autoDispose<List<DeletedFile>>((
  ref,
) async {
  final h = await ref.watch(historyProvider.future);
  final core = ref.read(coreServiceProvider);
  final found = <String, DeletedFile>{};
  for (final v in ancestorsOf(h)) {
    if (v.isRoot) continue;
    final cmp = await core.compare(v.id, h.head);
    for (final f in cmp.files) {
      if (f.status == FileStatus.removed && !found.containsKey(f.path)) {
        found[f.path] = DeletedFile(path: f.path, lastVersion: v);
      }
    }
  }
  return found.values.toList()..sort((a, b) => a.path.compareTo(b.path));
});

/// Route `/recovery` (CV-08): bring back deleted files, roll the workspace
/// back, check integrity and resolve sync conflicts. Every recovery action is
/// a new recorded operation; nothing here rewrites history.
class RecoveryPage extends ConsumerWidget {
  const RecoveryPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context);
    final history = ref.watch(historyProvider);
    final deleted = ref.watch(deletedFilesProvider);
    final core = ref.read(coreServiceProvider);
    final theme = Theme.of(context);

    Widget section(String title, IconData icon) => Padding(
      padding: const EdgeInsets.fromLTRB(16, 20, 16, 4),
      child: Row(
        children: [
          Icon(icon, size: 20, color: theme.colorScheme.primary),
          const SizedBox(width: 8),
          Text(title, style: theme.textTheme.titleMedium),
        ],
      ),
    );

    return Scaffold(
      appBar: AppBar(
        title: Text(l10n.titleRecovery),
        actions: const [UndoRedoButtons()],
      ),
      body: AsyncBody<HistorySnapshot>(
        value: history,
        onRetry: () => ref.invalidate(historyProvider),
        builder: (h) {
          final conflicts = h.branches
              .where((b) => b.origin == BranchOrigin.conflict)
              .toList();
          final recent = ancestorsOf(h, limit: 8);
          return ListView(
            padding: const EdgeInsets.only(bottom: 24),
            children: [
              Card(
                margin: const EdgeInsets.fromLTRB(12, 12, 12, 0),
                child: ListTile(
                  leading: const Icon(Icons.shield_outlined),
                  title: const Text('Check history integrity'),
                  subtitle: const Text(
                    'Re-verifies every version and the tamper-evident hash '
                    'chain.',
                  ),
                  trailing: FilledButton.tonal(
                    onPressed: () async {
                      final r = await runCoreAction(context, core.verify);
                      if (r != null && context.mounted) {
                        showMessage(
                          context,
                          'All good: ${r.versions} versions verified.',
                        );
                      }
                    },
                    child: const Text('Verify'),
                  ),
                ),
              ),
              if (conflicts.isNotEmpty) ...[
                section('Sync conflicts', Icons.call_split),
                for (final b in conflicts)
                  ListTile(
                    leading: const Icon(Icons.warning_amber),
                    title: Text(b.name),
                    subtitle: Text(
                      'Created ${relativeTime(b.createdAt)}. Both versions are '
                      'kept.',
                    ),
                    trailing: TextButton(
                      onPressed: () => context.push(
                        AppRoutes.compare(h.head, b.headVersionId),
                      ),
                      child: const Text('Compare'),
                    ),
                  ),
              ],
              section('Deleted files', Icons.delete_sweep_outlined),
              deleted.when(
                loading: () => const Padding(
                  padding: EdgeInsets.all(16),
                  child: LinearProgressIndicator(),
                ),
                error: (e, _) => ListTile(title: Text(describeError(e))),
                data: (files) => files.isEmpty
                    ? const ListTile(
                        title: Text('No deleted files in recent history.'),
                      )
                    : Column(
                        children: [
                          for (final f in files)
                            ListTile(
                              leading: const Icon(Icons.description_outlined),
                              title: Text(f.path),
                              subtitle: Text(
                                'Last seen in "${f.lastVersion.label ?? shortId(f.lastVersion.id)}"'
                                ' · ${relativeTime(f.lastVersion.createdAt)}',
                              ),
                              trailing: FilledButton.tonalIcon(
                                key: Key('bring-back-${f.path}'),
                                onPressed: () => runCoreAction(
                                  context,
                                  () => core.restore(
                                    f.lastVersion.id,
                                    path: f.path,
                                  ),
                                  success: 'Brought back ${f.path}',
                                ),
                                icon: const Icon(Icons.restore),
                                label: const Text('Bring back'),
                              ),
                            ),
                        ],
                      ),
              ),
              section('Roll back the workspace', Icons.history),
              if (recent.isEmpty)
                const ListTile(title: Text('No earlier versions yet.')),
              for (final v in recent)
                ListTile(
                  title: Text(
                    v.label ?? (v.isRoot ? 'Workspace created' : shortId(v.id)),
                  ),
                  subtitle: Text(relativeTime(v.createdAt)),
                  trailing: Wrap(
                    spacing: 4,
                    children: [
                      IconButton(
                        tooltip: 'See what changed since',
                        icon: const Icon(Icons.compare_arrows),
                        onPressed: () =>
                            context.push(AppRoutes.compare(v.id, h.head)),
                      ),
                      if (!v.isRoot)
                        IconButton(
                          tooltip: 'Restore the workspace to this version',
                          icon: const Icon(Icons.settings_backup_restore),
                          onPressed: () async {
                            final ok = await confirmAction(
                              context,
                              title: 'Roll back the workspace?',
                              message:
                                  'All files go back to this version. It is '
                                  'recorded as new operations, so it can be '
                                  'undone.',
                              confirm: 'Roll back',
                            );
                            if (!ok || !context.mounted) return;
                            await runWithProgress(
                              context,
                              title: 'Restoring',
                              action: (cancel, onProgress) => core.restore(
                                v.id,
                                cancel: cancel,
                                onProgress: onProgress,
                              ),
                              success: 'Workspace rolled back',
                            );
                          },
                        ),
                    ],
                  ),
                ),
            ],
          );
        },
      ),
    );
  }
}
