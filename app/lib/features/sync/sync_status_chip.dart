import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../app/routes.dart';
import '../../cloud/cloud_providers.dart';
import '../../l10n/app_localizations.dart';

/// Compact sync indicator for app bars (CV-10): offline, syncing, pending
/// count, conflicts or errors. Tapping opens the Sync page.
class SyncStatusChip extends ConsumerWidget {
  const SyncStatusChip({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final s = ref.watch(syncControllerProvider);
    final scheme = Theme.of(context).colorScheme;
    final (IconData icon, String tip, Color? color) = switch (s.phase) {
      SyncPhase.disabled => (
        Icons.cloud_off_outlined,
        'Cloud sync is off',
        null,
      ),
      SyncPhase.signedOut => (Icons.cloud_outlined, 'Sign in to sync', null),
      SyncPhase.notLinked => (
        Icons.cloud_upload_outlined,
        'This workspace is not synced yet',
        null,
      ),
      SyncPhase.locked => (
        Icons.lock_outline,
        AppLocalizations.of(context).keyLocked,
        null,
      ),
      SyncPhase.syncing => (Icons.sync, 'Syncing…', scheme.primary),
      SyncPhase.offline => (
        Icons.cloud_off,
        "Offline. ${s.pending} change(s) waiting.",
        scheme.outline,
      ),
      SyncPhase.error => (
        Icons.sync_problem,
        s.message ?? 'Sync failed',
        scheme.error,
      ),
      SyncPhase.idle =>
        s.unreadConflicts.isNotEmpty
            ? (
                Icons.call_split,
                'Sync created a conflict branch',
                scheme.tertiary,
              )
            : s.pending > 0
            ? (
                Icons.cloud_queue,
                '${s.pending} change(s) waiting to sync',
                null,
              )
            : s.lastSyncAt == null
            ? (Icons.cloud_queue, 'Ready to sync', null)
            : (Icons.cloud_done_outlined, 'All changes synced', scheme.primary),
    };
    return IconButton(
      key: const Key('sync-status'),
      tooltip: tip,
      onPressed: () => context.go(AppRoutes.sync),
      icon: Badge(
        isLabelVisible: s.pending > 0 && s.phase != SyncPhase.disabled,
        label: Text('${s.pending}'),
        child: Icon(icon, color: color),
      ),
    );
  }
}
