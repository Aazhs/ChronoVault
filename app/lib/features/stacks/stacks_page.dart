import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../app/providers.dart';
import '../../core/contracts/contracts.dart';
import '../../l10n/app_localizations.dart';
import '../common/core_ui.dart';

/// Route `/stacks` (CV-08): visualizes the core's custom linked-list undo and
/// redo stacks, top of stack first, so the data structures are visible.
class StacksPage extends ConsumerWidget {
  const StacksPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context);
    final stacks = ref.watch(stackStateProvider);
    final core = ref.read(coreServiceProvider);
    return Scaffold(
      appBar: AppBar(title: Text(l10n.titleStacks)),
      body: AsyncBody<StackState>(
        value: stacks,
        onRetry: () => ref.invalidate(stackStateProvider),
        builder: (s) => LayoutBuilder(
          builder: (context, c) {
            final wide = c.maxWidth >= 700;
            final undo = _StackColumn(
              title: 'Undo stack',
              icon: Icons.undo,
              items: s.undo,
              scrollable: wide,
              emptyText: 'Nothing to undo',
              actionLabel: 'Undo top',
              onAction: s.canUndo
                  ? () => runCoreAction(context, core.undo)
                  : null,
            );
            final redo = _StackColumn(
              title: 'Redo stack',
              icon: Icons.redo,
              items: s.redo,
              scrollable: wide,
              emptyText: 'Nothing to redo',
              actionLabel: 'Redo top',
              onAction: s.canRedo
                  ? () => runCoreAction(context, core.redo)
                  : null,
            );
            final explainer = Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
              child: Text(
                'Newest changes appear first, including saves from other apps. '
                'Undo keeps your history. A new edit clears Redo.',
                style: Theme.of(context).textTheme.bodySmall,
              ),
            );
            if (wide) {
              return Column(
                children: [
                  explainer,
                  Expanded(
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Expanded(child: undo),
                        const VerticalDivider(width: 1),
                        Expanded(child: redo),
                      ],
                    ),
                  ),
                ],
              );
            }
            return ListView(children: [explainer, undo, const Divider(), redo]);
          },
        ),
      ),
    );
  }
}

class _StackColumn extends StatelessWidget {
  const _StackColumn({
    required this.title,
    required this.icon,
    required this.items,
    required this.scrollable,
    required this.emptyText,
    required this.actionLabel,
    required this.onAction,
  });

  final String title;
  final IconData icon;
  final List<OperationSummary> items;
  final bool scrollable;
  final String emptyText;
  final String actionLabel;
  final VoidCallback? onAction;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              Icon(icon),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  '$title (${items.length})',
                  style: theme.textTheme.titleMedium,
                ),
              ),
              FilledButton.tonal(onPressed: onAction, child: Text(actionLabel)),
            ],
          ),
          const SizedBox(height: 12),
          if (items.isEmpty)
            Container(
              padding: const EdgeInsets.all(24),
              decoration: BoxDecoration(
                border: Border.all(color: theme.colorScheme.outlineVariant),
                borderRadius: BorderRadius.circular(12),
              ),
              child: Text(emptyText, textAlign: TextAlign.center),
            ),
          if (items.isNotEmpty)
            if (scrollable)
              Expanded(
                child: ListView.builder(
                  primary: false,
                  itemCount: items.length,
                  itemBuilder: (context, i) => _entry(theme, i),
                ),
              )
            else
              for (var i = 0; i < items.length; i++) _entry(theme, i),
        ],
      ),
    );
  }

  Widget _entry(ThemeData theme, int i) => Padding(
    padding: const EdgeInsets.only(bottom: 6),
    child: Material(
      color: i == 0
          ? theme.colorScheme.primaryContainer
          : theme.colorScheme.surfaceContainerHigh,
      borderRadius: BorderRadius.circular(10),
      child: ListTile(
        dense: true,
        leading: Icon(iconForKind(items[i].kind)),
        title: Text(
          describeSummary(items[i]),
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
        ),
        subtitle: Text(relativeTime(items[i].createdAt)),
        trailing: i == 0 ? const Text('TOP') : Text('${i + 1}'),
      ),
    ),
  );
}
