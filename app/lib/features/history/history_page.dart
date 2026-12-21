import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../app/providers.dart';
import '../../app/routes.dart';
import '../../core/contracts/contracts.dart';
import '../../core/core_service.dart';
import '../../l10n/app_localizations.dart';
import '../common/core_ui.dart';

/// Colors for branch lanes, picked by branch index.
List<Color> branchPalette(ColorScheme s) => [
  s.primary,
  s.tertiary,
  Colors.teal,
  Colors.orange,
  Colors.pink,
  Colors.indigo,
  Colors.brown,
];

/// Route `/history` (CV-08): branch timeline. Every version is a row in its
/// branch's lane; rows offer compare, checkout, branch and restore. Two rows
/// can be selected to compare them.
class HistoryPage extends ConsumerStatefulWidget {
  const HistoryPage({super.key});

  @override
  ConsumerState<HistoryPage> createState() => _HistoryPageState();
}

class _HistoryPageState extends ConsumerState<HistoryPage> {
  final List<String> _selected = [];
  String? _branchFilter;

  CoreService get _core => ref.read(coreServiceProvider);

  void _toggle(String id) => setState(() {
    if (_selected.contains(id)) {
      _selected.remove(id);
    } else {
      if (_selected.length == 2) _selected.removeAt(0);
      _selected.add(id);
    }
  });

  Future<void> _checkout(Version v) async {
    final ok = await confirmAction(
      context,
      title: 'Check out this version?',
      message:
          'Files in the workspace change to how they were at "${v.label ?? shortId(v.id)}". '
          'Nothing is deleted from history. If a file has changes that are not '
          'recorded yet, ChronoVault stops instead of overwriting them.',
      confirm: 'Check out',
    );
    if (!ok || !mounted) return;
    await runWithProgress(
      context,
      title: 'Checking out',
      action: (cancel, onProgress) =>
          _core.checkout(v.id, cancel: cancel, onProgress: onProgress),
      success: 'Checked out ${v.label ?? shortId(v.id)}',
    );
  }

  Future<void> _branchFrom(Version v) async {
    final name = await promptText(
      context,
      title: 'New branch',
      label: 'Branch name',
      confirm: 'Create',
      validate: (s) =>
          s.isEmpty || s.length > 128 ? 'Use 1 to 128 characters' : null,
    );
    if (name == null || !mounted) return;
    final branch = await runCoreAction(
      context,
      () => _core.createBranch(name, fromVersionId: v.id),
    );
    if (branch == null || !mounted) return;
    final switchNow = await confirmAction(
      context,
      title: 'Switch to "${branch.name}"?',
      message: 'The branch was created. Switch to it now to continue there?',
      confirm: 'Switch',
    );
    if (switchNow && mounted) {
      await runWithProgress(
        context,
        title: 'Switching branch',
        action: (cancel, onProgress) => _core.checkout(
          branch.headVersionId,
          cancel: cancel,
          onProgress: onProgress,
        ),
      );
    }
  }

  Future<void> _restoreAll(Version v) async {
    final ok = await confirmAction(
      context,
      title: 'Restore the whole workspace?',
      message:
          'Every file goes back to how it was at "${v.label ?? shortId(v.id)}". '
          'This is recorded as new operations, so you can undo it and nothing '
          'in history is lost.',
      confirm: 'Restore',
    );
    if (!ok || !mounted) return;
    await runWithProgress(
      context,
      title: 'Restoring',
      action: (cancel, onProgress) =>
          _core.restore(v.id, cancel: cancel, onProgress: onProgress),
      success: 'Workspace restored',
    );
  }

  Future<void> _verify() async {
    final r = await runCoreAction(context, _core.verify);
    if (r != null && mounted) {
      showMessage(
        context,
        'History verified: ${r.versions} versions, ${r.operations} operations, '
        'hash chain intact.',
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final history = ref.watch(historyProvider);
    return Scaffold(
      appBar: AppBar(
        title: Text(l10n.titleHistory),
        actions: [
          IconButton(
            tooltip: 'Verify history integrity',
            icon: const Icon(Icons.verified_outlined),
            onPressed: _verify,
          ),
          const UndoRedoButtons(),
        ],
      ),
      floatingActionButton: _selected.length == 2
          ? FloatingActionButton.extended(
              key: const Key('compare-selected'),
              onPressed: () {
                final h = history.value!;
                final a = h.versionById(_selected[0])!;
                final b = h.versionById(_selected[1])!;
                final (from, to) = a.lamport <= b.lamport ? (a, b) : (b, a);
                context.push(AppRoutes.compare(from.id, to.id));
              },
              icon: const Icon(Icons.compare_arrows),
              label: const Text('Compare'),
            )
          : null,
      body: AsyncBody<HistorySnapshot>(
        value: history,
        onRetry: () => ref.invalidate(historyProvider),
        builder: (h) => _buildTimeline(context, h),
      ),
    );
  }

  Widget _buildTimeline(BuildContext context, HistorySnapshot h) {
    final scheme = Theme.of(context).colorScheme;
    final palette = branchPalette(scheme);
    final laneOf = {
      for (var i = 0; i < h.branches.length; i++) h.branches[i].id: i,
    };
    Color colorOf(String branchId) =>
        palette[(laneOf[branchId] ?? 0) % palette.length];
    final versions = [...h.versions]
      ..sort((a, b) {
        final c = b.lamport.compareTo(a.lamport);
        return c != 0 ? c : b.createdAt.compareTo(a.createdAt);
      });
    final shown = _branchFilter == null
        ? versions
        : versions.where((v) => v.branchId == _branchFilter).toList();
    final heads = {for (final b in h.branches) b.headVersionId: b};
    final conflicts = h.branches.where(
      (b) => b.origin == BranchOrigin.conflict,
    );

    return Column(
      children: [
        if (conflicts.isNotEmpty)
          MaterialBanner(
            leading: const Icon(Icons.call_split),
            content: Text(
              '${conflicts.length} conflict branch'
              '${conflicts.length == 1 ? '' : 'es'} from sync. Your work and the '
              'other device’s work are both kept. Compare them, then continue '
              'on the one you want.',
            ),
            actions: [
              TextButton(
                onPressed: () {
                  final c = conflicts.first;
                  context.push(AppRoutes.compare(h.head, c.headVersionId));
                },
                child: const Text('Compare'),
              ),
            ],
          ),
        SizedBox(
          height: 56,
          child: ListView(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            children: [
              Padding(
                padding: const EdgeInsets.only(right: 8),
                child: ChoiceChip(
                  label: const Text('All branches'),
                  selected: _branchFilter == null,
                  onSelected: (_) => setState(() => _branchFilter = null),
                ),
              ),
              for (final b in h.branches)
                Padding(
                  padding: const EdgeInsets.only(right: 8),
                  child: ChoiceChip(
                    avatar: Icon(
                      b.origin == BranchOrigin.conflict
                          ? Icons.warning_amber
                          : Icons.circle,
                      size: 14,
                      color: colorOf(b.id),
                    ),
                    label: Text(
                      b.id == h.currentBranch ? '${b.name} (current)' : b.name,
                    ),
                    selected: _branchFilter == b.id,
                    onSelected: (_) => setState(() => _branchFilter = b.id),
                  ),
                ),
            ],
          ),
        ),
        if (_selected.isNotEmpty)
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    _selected.length == 1
                        ? 'Select one more version to compare'
                        : 'Two versions selected',
                  ),
                ),
                TextButton(
                  onPressed: () => setState(_selected.clear),
                  child: const Text('Clear'),
                ),
              ],
            ),
          ),
        Expanded(
          child: ListView.builder(
            padding: const EdgeInsets.only(bottom: 88),
            itemCount: shown.length,
            itemBuilder: (context, i) {
              final v = shown[i];
              final branch = h.branchById(v.branchId);
              final headOf = heads[v.id];
              final isHead = v.id == h.head;
              return _VersionRow(
                key: ValueKey(v.id),
                version: v,
                lanes: h.branches.length,
                lane: laneOf[v.branchId] ?? 0,
                color: colorOf(v.branchId),
                branchName: branch?.name ?? 'unknown',
                headOf: headOf?.name,
                isHead: isHead,
                selected: _selected.contains(v.id),
                onSelect: () => _toggle(v.id),
                onCompareHead: isHead
                    ? null
                    : () => context.push(AppRoutes.compare(v.id, h.head)),
                onCheckout: isHead ? null : () => _checkout(v),
                onBranch: () => _branchFrom(v),
                onRestore: isHead || v.isRoot ? null : () => _restoreAll(v),
              );
            },
          ),
        ),
      ],
    );
  }
}

class _VersionRow extends StatelessWidget {
  const _VersionRow({
    super.key,
    required this.version,
    required this.lanes,
    required this.lane,
    required this.color,
    required this.branchName,
    required this.headOf,
    required this.isHead,
    required this.selected,
    required this.onSelect,
    required this.onCompareHead,
    required this.onCheckout,
    required this.onBranch,
    required this.onRestore,
  });

  final Version version;
  final int lanes;
  final int lane;
  final Color color;
  final String branchName;
  final String? headOf;
  final bool isHead;
  final bool selected;
  final VoidCallback onSelect;
  final VoidCallback? onCompareHead;
  final VoidCallback? onCheckout;
  final VoidCallback onBranch;
  final VoidCallback? onRestore;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final laneCount = lanes.clamp(1, 6);
    final title =
        version.label ??
        (version.isRoot ? 'Workspace created' : shortId(version.id));
    return Semantics(
      label: '$title on $branchName${isHead ? ', current version' : ''}',
      selected: selected,
      child: InkWell(
        onTap: onSelect,
        child: Container(
          color: selected ? theme.colorScheme.secondaryContainer : null,
          padding: const EdgeInsets.symmetric(horizontal: 12),
          child: Row(
            children: [
              SizedBox(
                width: 18.0 * laneCount + 8,
                height: 64,
                child: CustomPaint(
                  painter: _LanePainter(
                    lanes: laneCount,
                    lane: lane.clamp(0, laneCount - 1),
                    color: color,
                    lineColor: theme.colorScheme.outlineVariant,
                    filled: isHead,
                  ),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Flexible(
                          child: Text(
                            title,
                            overflow: TextOverflow.ellipsis,
                            style: theme.textTheme.bodyLarge?.copyWith(
                              fontWeight: isHead ? FontWeight.w600 : null,
                            ),
                          ),
                        ),
                        if (isHead) ...[
                          const SizedBox(width: 6),
                          _Tag(text: 'HEAD', color: theme.colorScheme.primary),
                        ],
                        if (headOf != null) ...[
                          const SizedBox(width: 6),
                          _Tag(text: headOf!, color: color),
                        ],
                      ],
                    ),
                    Text(
                      '$branchName · ${relativeTime(version.createdAt)} · '
                      '#${version.lamport}',
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
              PopupMenuButton<String>(
                tooltip: 'Version actions',
                onSelected: (v) => switch (v) {
                  'compare' => onCompareHead?.call(),
                  'checkout' => onCheckout?.call(),
                  'branch' => onBranch(),
                  'restore' => onRestore?.call(),
                  'select' => onSelect(),
                  _ => null,
                },
                itemBuilder: (_) => [
                  PopupMenuItem(
                    value: 'compare',
                    enabled: onCompareHead != null,
                    child: const Text('Compare with current'),
                  ),
                  const PopupMenuItem(
                    value: 'select',
                    child: Text('Select to compare'),
                  ),
                  PopupMenuItem(
                    value: 'checkout',
                    enabled: onCheckout != null,
                    child: const Text('Check out'),
                  ),
                  const PopupMenuItem(
                    value: 'branch',
                    child: Text('New branch from here'),
                  ),
                  PopupMenuItem(
                    value: 'restore',
                    enabled: onRestore != null,
                    child: const Text('Restore workspace to this'),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _Tag extends StatelessWidget {
  const _Tag({required this.text, required this.color});
  final String text;
  final Color color;

  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
    decoration: BoxDecoration(
      border: Border.all(color: color),
      borderRadius: BorderRadius.circular(8),
    ),
    child: Text(
      text,
      style: Theme.of(context).textTheme.labelSmall
          ?.copyWith(color: color, fontWeight: FontWeight.w600),
    ),
  );
}

class _LanePainter extends CustomPainter {
  _LanePainter({
    required this.lanes,
    required this.lane,
    required this.color,
    required this.lineColor,
    required this.filled,
  });

  final int lanes;
  final int lane;
  final Color color;
  final Color lineColor;
  final bool filled;

  @override
  void paint(Canvas canvas, Size size) {
    final line = Paint()
      ..color = lineColor
      ..strokeWidth = 2;
    for (var i = 0; i < lanes; i++) {
      final x = 9.0 + i * 18;
      canvas.drawLine(Offset(x, 0), Offset(x, size.height), line);
    }
    final x = 9.0 + lane * 18;
    final c = Offset(x, size.height / 2);
    canvas.drawLine(
      Offset(x, 0),
      Offset(x, size.height),
      Paint()
        ..color = color
        ..strokeWidth = 3,
    );
    canvas.drawCircle(c, 7, Paint()..color = color);
    if (!filled) {
      canvas.drawCircle(c, 4, Paint()..color = const Color(0xFFFFFFFF));
    }
  }

  @override
  bool shouldRepaint(_LanePainter old) =>
      old.lanes != lanes ||
      old.lane != lane ||
      old.color != color ||
      old.filled != filled ||
      old.lineColor != lineColor;
}
