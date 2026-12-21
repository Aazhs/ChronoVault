import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../app/providers.dart';
import '../../core/contracts/contracts.dart';
import '../common/core_ui.dart';
import '../compare/compare_page.dart';

/// One stop on the scrubber: a version where [path] had a distinct content.
class FileRevision {
  const FileRevision({required this.version, required this.text});
  final Version version;

  /// Null when the file did not exist in this version.
  final String? text;
}

/// How many versions of the current line the scrubber inspects.
const scrubberDepth = 120;

/// Distinct revisions of a file along the current line, oldest first. Built
/// from exact per-version content (`CoreService.readTextAt`), keeping only
/// versions where the content changed.
final fileRevisionsProvider = FutureProvider.autoDispose
    .family<List<FileRevision>, String>((ref, path) async {
      final h = await ref.watch(historyProvider.future);
      final core = ref.read(coreServiceProvider);
      final chain = <Version>[];
      String? cur = h.head;
      while (cur != null && chain.length < scrubberDepth) {
        final v = h.versionById(cur);
        if (v == null) break;
        chain.add(v);
        cur = v.firstParentId;
      }
      final out = <FileRevision>[];
      String? last;
      var first = true;
      for (final v in chain.reversed) {
        if (v.isRoot) continue;
        String? text;
        try {
          text = await core.readTextAt(v.id, path);
        } on CoreException catch (e) {
          if (e.code != CoreErrorCode.notFound) rethrow;
        }
        if (first || text != last) {
          if (!(first && text == null)) {
            out.add(FileRevision(version: v, text: text));
          }
          first = false;
          last = text;
        }
      }
      return out;
    });

/// Route `/workspace/file/history?path=` (CV-19): a slider that scrubs
/// through a file's history with a live preview and the exact diff against
/// the previous stop. "Restore this version" records a restore operation.
class FileHistoryPage extends ConsumerStatefulWidget {
  const FileHistoryPage({super.key, required this.path});
  final String path;

  @override
  ConsumerState<FileHistoryPage> createState() => _FileHistoryPageState();
}

class _FileHistoryPageState extends ConsumerState<FileHistoryPage> {
  int? _index;
  bool _showDiff = false;

  void _move(int delta, int count) {
    final i = (_index ?? count - 1) + delta;
    if (i >= 0 && i < count) setState(() => _index = i);
  }

  @override
  Widget build(BuildContext context) {
    final revisions = ref.watch(fileRevisionsProvider(widget.path));
    return Scaffold(
      appBar: AppBar(
        title: Text(
          'Time travel: ${widget.path}',
          overflow: TextOverflow.ellipsis,
        ),
        actions: [
          IconButton(
            tooltip: _showDiff ? 'Show content' : 'Show changes',
            icon: Icon(
              _showDiff ? Icons.article_outlined : Icons.difference_outlined,
            ),
            onPressed: () => setState(() => _showDiff = !_showDiff),
          ),
        ],
      ),
      body: AsyncBody<List<FileRevision>>(
        value: revisions,
        onRetry: () => ref.invalidate(fileRevisionsProvider(widget.path)),
        builder: (list) {
          if (list.isEmpty) {
            return const EmptyState(
              icon: Icons.history_toggle_off,
              title: 'No history for this file yet',
            );
          }
          final i = (_index ?? list.length - 1).clamp(0, list.length - 1);
          final rev = list[i];
          final prev = i > 0 ? list[i - 1] : null;
          final isLatest = i == list.length - 1;
          return CallbackShortcuts(
            bindings: {
              const SingleActivator(LogicalKeyboardKey.arrowLeft): () =>
                  _move(-1, list.length),
              const SingleActivator(LogicalKeyboardKey.arrowRight): () =>
                  _move(1, list.length),
            },
            child: Focus(
              autofocus: true,
              child: Column(
                children: [
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
                    child: Row(
                      children: [
                        IconButton(
                          tooltip: 'Older',
                          icon: const Icon(Icons.chevron_left),
                          onPressed: i > 0
                              ? () => _move(-1, list.length)
                              : null,
                        ),
                        Expanded(
                          child: Semantics(
                            label: 'Version ${i + 1} of ${list.length}',
                            child: Slider(
                              key: const Key('scrubber'),
                              value: i.toDouble(),
                              min: 0,
                              max: (list.length - 1).toDouble().clamp(
                                0,
                                double.infinity,
                              ),
                              divisions: list.length > 1
                                  ? list.length - 1
                                  : null,
                              label:
                                  rev.version.label ?? shortId(rev.version.id),
                              onChanged: list.length > 1
                                  ? (v) => setState(() => _index = v.round())
                                  : null,
                            ),
                          ),
                        ),
                        IconButton(
                          tooltip: 'Newer',
                          icon: const Icon(Icons.chevron_right),
                          onPressed: isLatest
                              ? null
                              : () => _move(1, list.length),
                        ),
                      ],
                    ),
                  ),
                  ListTile(
                    title: Text(rev.version.label ?? shortId(rev.version.id)),
                    subtitle: Text(
                      '${i + 1} of ${list.length} · '
                      '${relativeTime(rev.version.createdAt)}'
                      '${isLatest ? ' · current' : ''}',
                    ),
                    trailing: FilledButton.icon(
                      key: const Key('restore-revision'),
                      onPressed: isLatest || rev.text == null
                          ? null
                          : () => runCoreAction(
                              context,
                              () => ref
                                  .read(coreServiceProvider)
                                  .restore(rev.version.id, path: widget.path),
                              success:
                                  'Restored this version of ${widget.path}',
                            ),
                      icon: const Icon(Icons.restore),
                      label: const Text('Restore this version'),
                    ),
                  ),
                  const Divider(height: 1),
                  Expanded(
                    child: _showDiff
                        ? _RevisionDiff(
                            path: widget.path,
                            from: prev?.version.id,
                            to: rev.version.id,
                          )
                        : _Preview(text: rev.text),
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }
}

class _Preview extends StatelessWidget {
  const _Preview({required this.text});
  final String? text;

  @override
  Widget build(BuildContext context) {
    if (text == null) {
      return const EmptyState(
        icon: Icons.delete_outline,
        title: 'The file did not exist in this version',
      );
    }
    return SingleChildScrollView(
      padding: const EdgeInsets.all(16),
      child: SelectableText(
        text!.isEmpty ? '(empty file)' : text!,
        style: Theme.of(context).textTheme.bodyMedium
            ?.copyWith(fontFamily: 'monospace', height: 1.4),
      ),
    );
  }
}

class _RevisionDiff extends ConsumerWidget {
  const _RevisionDiff({
    required this.path,
    required this.from,
    required this.to,
  });
  final String path;
  final String? from;
  final String to;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (from == null) {
      return const EmptyState(
        icon: Icons.fiber_new_outlined,
        title: 'First version of this file',
      );
    }
    final cmp = ref.watch(comparisonProvider((from: from!, to: to)));
    return AsyncBody<VersionComparison>(
      value: cmp,
      builder: (c) {
        final changes = c.files
            .where((f) => f.path == path || f.oldPath == path)
            .where((f) => f.status != FileStatus.unchanged)
            .toList();
        if (changes.isEmpty) {
          return const EmptyState(
            icon: Icons.check,
            title: 'No changes to this file',
          );
        }
        return ListView(
          children: [for (final f in changes) FileDiffCard(change: f)],
        );
      },
    );
  }
}
