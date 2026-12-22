import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;

import '../../app/providers.dart';
import '../../app/routes.dart';
import '../../cloud/cloud_providers.dart';
import '../../core/contracts/contracts.dart';
import '../../core/core_service.dart';
import '../../core/workspace_paths.dart';
import '../../l10n/app_localizations.dart';
import '../common/core_ui.dart';
import '../sync/account_access.dart';
import '../sync/sync_status_chip.dart';

/// Route `/workspace` (CV-08): the workspace browser. Lists the working tree,
/// creates files and runs rename/move/delete through the core so every change
/// is a recorded, undoable operation.
class WorkspacePage extends ConsumerStatefulWidget {
  const WorkspacePage({super.key});

  @override
  ConsumerState<WorkspacePage> createState() => _WorkspacePageState();
}

class _WorkspacePageState extends ConsumerState<WorkspacePage> {
  String _filter = '';
  final Set<String> _expanded = <String>{};

  CoreService get _core => ref.read(coreServiceProvider);

  Future<void> _newFile() async {
    final path = await promptText(
      context,
      title: 'New file',
      label: 'Path, e.g. notes/today.md',
      confirm: 'Create',
      validate: validateRelativePath,
    );
    if (path == null || !mounted) return;
    final ok = await runCoreAction(
      context,
      () => _core.execute(OperationRequest.create(path, '')),
    );
    if (ok != null && mounted) context.push(AppRoutes.editor(path));
  }

  Future<void> _rename(WorkspaceFile f, {required bool move}) async {
    final target = await promptText(
      context,
      title: move ? 'Move ${f.path}' : 'Rename ${p.posix.basename(f.path)}',
      label: move ? 'New path' : 'New name',
      initial: move ? f.path : p.posix.basename(f.path),
      confirm: move ? 'Move' : 'Rename',
      validate: move
          ? validateRelativePath
          : (v) => v.isEmpty || v.contains('/') || v == '.' || v == '..'
                ? 'Enter a file name without "/"'
                : null,
    );
    if (target == null || !mounted) return;
    final dir = p.posix.dirname(f.path);
    final newPath = move
        ? target
        : (dir == '.' ? target : p.posix.join(dir, target));
    if (newPath == f.path) return;
    await runCoreAction(
      context,
      () => _core.execute(
        move
            ? OperationRequest.move(f.path, newPath)
            : OperationRequest.rename(f.path, newPath),
      ),
    );
  }

  Future<void> _delete(WorkspaceFile f) async {
    final ok = await confirmAction(
      context,
      title: 'Delete ${f.path}?',
      message:
          'The file is removed from the folder, but its history is kept. '
          'You can undo this or bring it back from the Recovery center.',
      confirm: 'Delete',
      destructive: true,
    );
    if (!ok || !mounted) return;
    await runCoreAction(
      context,
      () => _core.execute(OperationRequest.delete(f.path)),
      success: 'Deleted ${f.path}. Undo is available.',
    );
  }

  Future<void> _snapshot() async {
    final manifest = await runWithProgress(
      context,
      title: 'Taking a snapshot',
      action: (cancel, onProgress) =>
          _core.snapshot(cancel: cancel, onProgress: onProgress),
    );
    if (manifest != null && mounted) {
      final stats = manifest.deltaStats;
      final breakdown = stats == null
          ? ''
          : AppLocalizations.of(context).deltaSnapshot(
              formatBytes(stats.logicalBytesChanged),
              formatBytes(stats.newChunkBytes),
              formatBytes(stats.reusedChunkBytes),
            );
      showMessage(
        context,
        'Snapshot saved: ${manifest.entries.length} files, '
        '${formatBytes(manifest.totalSize)}${breakdown.isEmpty ? '' : ' · $breakdown'}',
      );
    }
  }

  bool _creating = false;
  bool _saving = false;

  Future<void> _createCloudWorkspace({required bool pick}) async {
    if (_creating) return;
    setState(() => _creating = true);
    try {
      final phase = await runCoreAction(context, () async {
        final member = ref.read(cloudUserProvider).value?.id;
        final root = pick
            ? await ref.read(workspacePickerProvider).pickFolder()
            : ref.read(workspaceRootProvider);
        if (!mounted || root == null || root.isEmpty) return null;
        final existing = ref.read(preferencesProvider).linkedWorkspaceId(root);
        final name = existing == null
            ? await promptText(
                context,
                title: 'Sync this folder across devices',
                label: 'Workspace name',
                initial: p.basename(root),
                confirm: 'Create workspace',
                validate: (v) => v.isEmpty || v.runes.length > 200
                    ? 'Use 1 to 200 characters'
                    : null,
              )
            : p.basename(root);
        if (!mounted ||
            name == null ||
            member == null ||
            member != ref.read(cloudUserProvider).value?.id) {
          return null;
        }
        if (!await ensureAccountAccess(context, ref, workspaceId: existing) ||
            !mounted ||
            member != ref.read(cloudUserProvider).value?.id) {
          return null;
        }
        setState(() => _saving = true);
        final sync = ref.read(syncControllerProvider.notifier);
        return existing == null
            ? sync.createWorkspaceFromFolder(root, name)
            : sync.connectAccountFolder(root, workspaceId: existing);
      });
      if (mounted && phase != null) {
        if (phase != WorkspaceKeyPhase.unlocked) {
          context.go(AppRoutes.sync);
        } else {
          showMessage(
            context,
            ref.read(preferencesProvider).autoSync
                ? 'Workspace linked. Open it from Sync on your other devices.'
                : 'Workspace linked. Choose Sync now to upload your files.',
          );
        }
      }
    } finally {
      if (mounted) {
        setState(() {
          _creating = false;
          _saving = false;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    ref.listen(workspaceRootProvider, (_, _) {
      _expanded.clear();
      _filter = '';
    });
    final files = ref.watch(workspaceFilesProvider);
    final root = ref.watch(workspaceRootProvider);
    final history = ref.watch(historyProvider).value;
    final pending = ref.watch(workspacePendingFilesProvider).value ?? const {};
    final signedIn = ref.watch(cloudUserProvider).value != null;
    final linked = ref.watch(linkedWorkspaceProvider);
    final canPick =
        signedIn && ref.watch(workspacePickerProvider).canPickFolder;
    final wide = MediaQuery.sizeOf(context).width >= 720;
    final cloudName = linked == null
        ? null
        : ref
              .watch(cloudWorkspacesProvider)
              .value
              ?.where((w) => w.id == linked)
              .firstOrNull
              ?.name;
    final branch = history?.branchById(history.currentBranch);
    final visible =
        files.value?.where((f) => !ignoredWorkspacePath(f.path)).toList() ??
        const <WorkspaceFile>[];
    final showNewFileFab = visible.isNotEmpty;
    final syncing = ref.watch(
      syncControllerProvider.select((s) => s.phase == SyncPhase.syncing),
    );
    return Scaffold(
      appBar: AppBar(
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              cloudName ??
                  (root == null ? l10n.titleWorkspace : p.basename(root)),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
            if (branch != null)
              Text(
                'on ${branch.name}',
                style: Theme.of(context).textTheme.bodySmall,
              ),
          ],
        ),
        actions: [
          if (_saving)
            const Center(
              child: SizedBox.square(
                dimension: 20,
                child: CircularProgressIndicator(strokeWidth: 2),
              ),
            )
          else if (wide && canPick)
            TextButton.icon(
              onPressed: _creating
                  ? null
                  : () => _createCloudWorkspace(pick: true),
              icon: const Icon(Icons.create_new_folder_outlined),
              label: const Text('New workspace from folder'),
            ),
          const SyncStatusChip(),
          const UndoRedoButtons(),
          IconButton(
            tooltip: l10n.titleStacks,
            icon: const Icon(Icons.layers_outlined),
            onPressed: () => context.go(AppRoutes.stacks),
          ),
          PopupMenuButton<String>(
            onSelected: (v) {
              if (v == 'snapshot') _snapshot();
              if (v == 'workspaces') context.go(AppRoutes.sync);
              if (v == 'change') {
                context.go(AppRoutes.onboardingRoute(change: true));
              }
              if (v == 'create-cloud') _createCloudWorkspace(pick: false);
              if (v == 'pick-cloud') _createCloudWorkspace(pick: true);
            },
            itemBuilder: (_) => [
              const PopupMenuItem(
                value: 'snapshot',
                child: Text('Take snapshot'),
              ),
              const PopupMenuItem(
                value: 'change',
                child: Text('Change workspace'),
              ),
              if (signedIn)
                const PopupMenuItem(
                  value: 'workspaces',
                  child: Text('Your workspaces'),
                ),
              if (signedIn && linked == null)
                PopupMenuItem(
                  enabled: !_creating,
                  value: 'create-cloud',
                  child: const Text('Sync this folder'),
                ),
              if (!wide && canPick)
                PopupMenuItem(
                  enabled: !_creating,
                  value: 'pick-cloud',
                  child: const Text('New workspace from folder'),
                ),
            ],
          ),
        ],
      ),
      floatingActionButton: showNewFileFab
          ? FloatingActionButton.extended(
              key: const Key('new-file'),
              onPressed: _newFile,
              icon: const Icon(Icons.note_add_outlined),
              label: const Text('New file'),
            )
          : null,
      body: AsyncBody<List<WorkspaceFile>>(
        key: ValueKey(root),
        value: files,
        onRetry: () => ref.invalidate(workspaceFilesProvider),
        builder: (_) {
          if (visible.isEmpty) {
            if (syncing) {
              return const Center(child: Text('Syncing files…'));
            }
            return EmptyState(
              icon: Icons.folder_open,
              title: 'No files yet',
              message:
                  'Create a file here, or copy files into the workspace '
                  'folder to start tracking changes.',
              action: FilledButton.icon(
                onPressed: _newFile,
                icon: const Icon(Icons.add),
                label: const Text('New file'),
              ),
            );
          }
          final query = _filter.trim().toLowerCase();
          final matches = visible
              .where((f) => f.path.toLowerCase().contains(query))
              .toList();
          final tree = _FileTree.fromFiles(matches, pending);
          final rows = tree.rows(
            searching: query.isNotEmpty,
            expanded: _expanded,
          );
          return RefreshIndicator(
            onRefresh: () async => ref.invalidate(workspaceFilesProvider),
            child: ListView.builder(
              padding: const EdgeInsets.only(bottom: 88),
              itemCount: rows.isEmpty ? 2 : rows.length + 1,
              itemBuilder: (context, i) {
                if (i == 0) {
                  return Padding(
                    padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
                    child: TextField(
                      decoration: InputDecoration(
                        prefixIcon: const Icon(Icons.search),
                        hintText: 'Search ${visible.length} files',
                        suffixText: query.isEmpty
                            ? null
                            : '${matches.length} found',
                        border: const OutlineInputBorder(),
                        isDense: true,
                      ),
                      onChanged: (v) => setState(() => _filter = v),
                    ),
                  );
                }
                if (rows.isEmpty) {
                  return const Padding(
                    padding: EdgeInsets.all(16),
                    child: Text('No matching files. Try another name or path.'),
                  );
                }
                final row = rows[i - 1];
                if (row.node.isFolder) {
                  final open =
                      query.isNotEmpty || _expanded.contains(row.node.path);
                  return _ExplorerRow(
                    row: row,
                    open: open,
                    onTap: query.isNotEmpty
                        ? null
                        : () => setState(() {
                            if (!_expanded.remove(row.node.path)) {
                              _expanded.add(row.node.path);
                            }
                          }),
                  );
                }
                final f = row.node.file!;
                return _FileTile(
                  row: row,
                  onOpen: () => context.push(AppRoutes.editor(f.path)),
                  onHistory: () => context.push(AppRoutes.fileHistory(f.path)),
                  onRename: () => _rename(f, move: false),
                  onMove: () => _rename(f, move: true),
                  onDelete: () => _delete(f),
                );
              },
            ),
          );
        },
      ),
    );
  }
}

final workspacePendingFilesProvider =
    FutureProvider.autoDispose<Map<String, QueueState>>((ref) async {
      if (!await ref.watch(coreSessionProvider.future) || !ref.mounted) {
        return const {};
      }
      ref.watch(coreStateChangesProvider);
      try {
        final pending = await ref.watch(coreServiceProvider).syncPending();
        final result = <String, QueueState>{};
        for (final item in pending) {
          if (item.state == QueueState.acked) continue;
          for (final path in [item.operation.path, item.operation.newPath]) {
            if (path != null && result[path] != QueueState.failed) {
              result[path] = item.state;
            }
          }
        }
        return result;
      } on Object {
        return const {};
      }
    });

class _FileTreeNode {
  _FileTreeNode.folder(this.path) : file = null, children = <_FileTreeNode>[];
  _FileTreeNode.file(this.file) : path = file!.path, children = const [];

  final String path;
  final WorkspaceFile? file;
  final List<_FileTreeNode> children;
  QueueState? status;
  bool get isFolder => file == null;
  String get name => path.isEmpty ? 'Workspace' : p.posix.basename(path);
}

class _FileTreeRow {
  const _FileTreeRow(this.node, this.depth);
  final _FileTreeNode node;
  final int depth;
}

class _FileTree {
  _FileTree(this.root);
  final _FileTreeNode root;

  factory _FileTree.fromFiles(
    Iterable<WorkspaceFile> files,
    Map<String, QueueState> pending,
  ) {
    final root = _FileTreeNode.folder('');
    final folders = <String, _FileTreeNode>{};
    for (final file in files) {
      final status = pending[file.path];
      var parent = root;
      final parts = file.path.split('/');
      for (var i = 0; i < parts.length - 1; i++) {
        final path = parts.take(i + 1).join('/');
        parent = folders.putIfAbsent(path, () {
          final created = _FileTreeNode.folder(path);
          parent.children.add(created);
          return created;
        });
        if (parent.status != QueueState.failed && status != null) {
          parent.status = status;
        }
      }
      parent.children.add(_FileTreeNode.file(file)..status = status);
    }
    void sort(_FileTreeNode node) {
      node.children.sort((a, b) {
        if (a.isFolder != b.isFolder) return a.isFolder ? -1 : 1;
        return a.name.toLowerCase().compareTo(b.name.toLowerCase());
      });
      for (final child in node.children) {
        if (child.isFolder) sort(child);
      }
    }

    sort(root);
    return _FileTree(root);
  }

  List<_FileTreeRow> rows({
    required bool searching,
    required Set<String> expanded,
  }) {
    final result = <_FileTreeRow>[];
    void walk(_FileTreeNode node, int depth) {
      for (final child in node.children) {
        result.add(_FileTreeRow(child, depth));
        if (child.isFolder && (searching || expanded.contains(child.path))) {
          walk(child, depth + 1);
        }
      }
    }

    walk(root, 0);
    return result;
  }
}

double _rowHeight(BuildContext context) => switch (Theme.of(context).platform) {
  TargetPlatform.android => 48,
  TargetPlatform.iOS => 44,
  _ => 36,
};

class _ExplorerRow extends StatelessWidget {
  const _ExplorerRow({
    required this.row,
    required this.onTap,
    this.open,
    this.trailing,
  });
  final _FileTreeRow row;
  final VoidCallback? onTap;
  final bool? open;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    final node = row.node;
    final theme = Theme.of(context);
    final dark = theme.brightness == Brightness.dark;
    final failed = node.status == QueueState.failed;
    final changed =
        failed ||
        node.status == QueueState.pending ||
        node.status == QueueState.inFlight;
    final color = !changed
        ? null
        : failed
        ? (dark ? const Color(0xffffa19b) : const Color(0xffb3261e))
        : (dark ? const Color(0xffffd54f) : const Color(0xff805b00));
    return LayoutBuilder(
      builder: (context, constraints) {
        final indent = (row.depth * 14.0).clamp(
          0.0,
          constraints.maxWidth * .32,
        );
        return Semantics(
          expanded: open,
          child: InkWell(
            onTap: onTap,
            child: Container(
              constraints: BoxConstraints(minHeight: _rowHeight(context)),
              padding: EdgeInsetsDirectional.only(
                start: 8 + indent,
                end: trailing == null ? 12 : 0,
              ),
              child: Row(
                children: [
                  SizedBox(
                    width: 20,
                    child: open == null
                        ? null
                        : Icon(
                            open! ? Icons.expand_more : Icons.chevron_right,
                            size: 18,
                          ),
                  ),
                  Icon(
                    open == null
                        ? Icons.description_outlined
                        : open!
                        ? Icons.folder_open
                        : Icons.folder_outlined,
                    size: 18,
                    color: color,
                  ),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Tooltip(
                      message: node.path,
                      excludeFromSemantics: true,
                      child: Text(
                        node.name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.bodyMedium?.copyWith(
                          color: color,
                          fontWeight: node.isFolder ? FontWeight.w600 : null,
                        ),
                      ),
                    ),
                  ),
                  if (changed)
                    Tooltip(
                      message: failed ? 'Sync failed' : 'Unsynced',
                      child: Icon(
                        failed
                            ? Icons.error_outline
                            : Icons.cloud_upload_outlined,
                        size: 17,
                        color: color,
                      ),
                    ),
                  ?trailing,
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}

class _FileTile extends StatelessWidget {
  const _FileTile({
    required this.row,
    required this.onOpen,
    required this.onHistory,
    required this.onRename,
    required this.onMove,
    required this.onDelete,
  });

  final _FileTreeRow row;
  final VoidCallback onOpen;
  final VoidCallback onHistory;
  final VoidCallback onRename;
  final VoidCallback onMove;
  final VoidCallback onDelete;

  @override
  Widget build(BuildContext context) {
    return _ExplorerRow(
      row: row,
      onTap: onOpen,
      trailing: PopupMenuButton<String>(
        tooltip: 'File actions',
        iconSize: 18,
        style: IconButton.styleFrom(
          minimumSize: Size.square(_rowHeight(context)),
          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
        ),
        onSelected: (v) => switch (v) {
          'history' => onHistory(),
          'rename' => onRename(),
          'move' => onMove(),
          'delete' => onDelete(),
          _ => null,
        },
        itemBuilder: (_) => const [
          PopupMenuItem(value: 'history', child: Text('Time travel')),
          PopupMenuItem(value: 'rename', child: Text('Rename')),
          PopupMenuItem(value: 'move', child: Text('Move')),
          PopupMenuItem(value: 'delete', child: Text('Delete')),
        ],
      ),
    );
  }
}
