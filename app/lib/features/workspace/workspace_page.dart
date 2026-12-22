import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;

import '../../app/providers.dart';
import '../../app/routes.dart';
import '../../core/contracts/contracts.dart';
import '../../core/core_service.dart';
import '../../l10n/app_localizations.dart';
import '../common/core_ui.dart';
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

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final files = ref.watch(workspaceFilesProvider);
    final root = ref.watch(workspaceRootProvider);
    final history = ref.watch(historyProvider).value;
    final branch = history?.branchById(history.currentBranch);
    final showNewFileFab = files.asData?.value.isNotEmpty ?? true;
    return Scaffold(
      appBar: AppBar(
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(root == null ? l10n.titleWorkspace : p.basename(root)),
            if (branch != null)
              Text(
                'on ${branch.name}',
                style: Theme.of(context).textTheme.bodySmall,
              ),
          ],
        ),
        actions: [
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
              if (v == 'change') {
                context.go(AppRoutes.onboardingRoute(change: true));
              }
            },
            itemBuilder: (_) => const [
              PopupMenuItem(value: 'snapshot', child: Text('Take snapshot')),
              PopupMenuItem(value: 'change', child: Text('Change workspace')),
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
        value: files,
        onRetry: () => ref.invalidate(workspaceFilesProvider),
        builder: (list) {
          if (list.isEmpty) {
            return EmptyState(
              icon: Icons.folder_open,
              title: 'No files yet',
              message:
                  'Create a file here, or copy files into the workspace '
                  'folder. Every change is recorded.',
              action: FilledButton.icon(
                onPressed: _newFile,
                icon: const Icon(Icons.add),
                label: const Text('New file'),
              ),
            );
          }
          final shown = _filter.isEmpty
              ? list
              : [
                  for (final f in list)
                    if (f.path.toLowerCase().contains(_filter.toLowerCase())) f,
                ];
          return RefreshIndicator(
            onRefresh: () async => ref.invalidate(workspaceFilesProvider),
            child: ListView.builder(
              padding: const EdgeInsets.only(bottom: 88),
              itemCount: shown.length + 1,
              itemBuilder: (context, i) {
                if (i == 0) {
                  return Padding(
                    padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
                    child: TextField(
                      decoration: InputDecoration(
                        prefixIcon: const Icon(Icons.search),
                        hintText: 'Filter ${list.length} files',
                        border: const OutlineInputBorder(),
                        isDense: true,
                      ),
                      onChanged: (v) => setState(() => _filter = v),
                    ),
                  );
                }
                final f = shown[i - 1];
                return _FileTile(
                  file: f,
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

class _FileTile extends StatelessWidget {
  const _FileTile({
    required this.file,
    required this.onOpen,
    required this.onHistory,
    required this.onRename,
    required this.onMove,
    required this.onDelete,
  });

  final WorkspaceFile file;
  final VoidCallback onOpen;
  final VoidCallback onHistory;
  final VoidCallback onRename;
  final VoidCallback onMove;
  final VoidCallback onDelete;

  @override
  Widget build(BuildContext context) {
    final dir = p.posix.dirname(file.path);
    return ListTile(
      leading: const Icon(Icons.description_outlined),
      title: Text(p.posix.basename(file.path)),
      subtitle: Text(
        dir == '.'
            ? formatBytes(file.size)
            : '$dir · ${formatBytes(file.size)}',
      ),
      onTap: onOpen,
      trailing: PopupMenuButton<String>(
        tooltip: 'File actions',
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
