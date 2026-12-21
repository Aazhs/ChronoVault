import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;

import '../../app/providers.dart';
import '../../app/routes.dart';
import '../../cloud/cloud_models.dart';
import '../../cloud/cloud_providers.dart';
import '../../cloud/sync_engine.dart';
import '../../l10n/app_localizations.dart';
import '../common/core_ui.dart';
import 'workspace_key_card.dart';

/// Route `/sync` (CV-10): account, workspace linking and membership, device
/// sync status with retry, delta stats (CV-16) and conflict notifications.
class SyncPage extends ConsumerWidget {
  const SyncPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context);
    final repo = ref.watch(cloudRepositoryProvider);
    final user = ref.watch(cloudUserProvider).value;
    final sync = ref.watch(syncControllerProvider);
    final linked = ref.watch(linkedWorkspaceProvider);

    Widget body;
    if (repo == null) {
      body = const EmptyState(
        icon: Icons.cloud_off_outlined,
        title: 'Cloud sync is off in this build',
        message: 'Everything keeps working offline on this device.',
      );
    } else if (user == null) {
      body = EmptyState(
        icon: Icons.cloud_outlined,
        title: 'Sync across your devices',
        message:
            'Sign in to back up your history and open this workspace on '
            'another device. Nothing leaves this device until you do.',
        action: FilledButton(
          key: const Key('go-sign-in'),
          onPressed: () => context.push(AppRoutes.signIn),
          child: const Text('Sign in'),
        ),
      );
    } else {
      body = ListView(
        padding: const EdgeInsets.only(bottom: 32),
        children: [
          _AccountTile(user: user),
          const Divider(),
          if (linked == null)
            const _LinkCard()
          else ...[
            WorkspaceKeyCard(key: ValueKey((linked, user.id))),
            if (sync.phase != SyncPhase.locked) _StatusCard(state: sync),
            if (sync.unreadConflicts.isNotEmpty) _ConflictCard(state: sync),
            if (sync.lastReport != null)
              SyncReportCard(report: sync.lastReport!, state: sync),
            _MembersCard(workspaceId: linked),
          ],
          const Divider(),
          _CloudWorkspacesCard(linked: linked),
        ],
      );
    }

    return Scaffold(
      appBar: AppBar(
        title: Text(l10n.titleSync),
        actions: [
          if (linked != null && user != null && sync.phase != SyncPhase.locked)
            IconButton(
              key: const Key('sync-now'),
              tooltip: 'Sync now',
              icon: const Icon(Icons.sync),
              onPressed: sync.phase == SyncPhase.syncing
                  ? null
                  : () => ref.read(syncControllerProvider.notifier).syncNow(),
            ),
        ],
      ),
      body: body,
    );
  }
}

class _AccountTile extends ConsumerWidget {
  const _AccountTile({required this.user});
  final CloudUser user;

  @override
  Widget build(BuildContext context, WidgetRef ref) => ListTile(
    leading: const CircleAvatar(child: Icon(Icons.person_outline)),
    title: Text(user.email ?? 'Signed in'),
    subtitle: Text('Device: ${deviceName()} (${devicePlatform()})'),
    trailing: TextButton(
      onPressed: () => runCoreAction(
        context,
        () => ref.read(cloudRepositoryProvider)!.signOut(),
        success: 'Signed out. Local history stays on this device.',
      ),
      child: const Text('Sign out'),
    ),
  );
}

class _LinkCard extends ConsumerWidget {
  const _LinkCard();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final root = ref.watch(workspaceRootProvider);
    final l10n = AppLocalizations.of(context);
    return Card(
      margin: const EdgeInsets.all(12),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(l10n.keySetup, style: Theme.of(context).textTheme.titleMedium),
            const SizedBox(height: 8),
            Text(l10n.keySetupBody),
            const SizedBox(height: 8),
            Text(l10n.keyWarning),
            const SizedBox(height: 12),
            FilledButton.icon(
              key: const Key('link-workspace'),
              onPressed: () async {
                final name = await promptText(
                  context,
                  title: 'Name the cloud workspace',
                  label: 'Name',
                  initial: root == null ? 'My workspace' : p.basename(root),
                  confirm: l10n.keyLink,
                  validate: (v) => v.isEmpty || v.length > 100
                      ? 'Use 1 to 100 characters'
                      : null,
                );
                if (name == null || !context.mounted) return;
                await runCoreAction(
                  context,
                  () => ref
                      .read(syncControllerProvider.notifier)
                      .linkCurrentWorkspace(name),
                  success: l10n.keyLinked,
                );
              },
              icon: const Icon(Icons.cloud_upload_outlined),
              label: const Text('Start syncing'),
            ),
          ],
        ),
      ),
    );
  }
}

class _StatusCard extends ConsumerWidget {
  const _StatusCard({required this.state});
  final SyncState state;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final online = ref.watch(onlineProvider).value ?? true;
    final (icon, title) = switch (state.phase) {
      SyncPhase.syncing => (Icons.sync, 'Syncing…'),
      SyncPhase.offline => (Icons.cloud_off, 'Offline'),
      SyncPhase.error => (Icons.sync_problem, 'Sync needs attention'),
      _ when state.pending > 0 => (
        Icons.cloud_queue,
        '${state.pending} change(s) waiting',
      ),
      _ => (Icons.cloud_done_outlined, 'Up to date'),
    };
    return Card(
      margin: const EdgeInsets.fromLTRB(12, 12, 12, 0),
      child: Column(
        children: [
          ListTile(
            leading: state.phase == SyncPhase.syncing
                ? const SizedBox.square(
                    dimension: 24,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : Icon(icon, color: theme.colorScheme.primary),
            title: Text(title),
            subtitle: Text(
              [
                if (!online) 'No network connection',
                if (state.lastSyncAt != null)
                  'Last synced ${relativeTime(state.lastSyncAt!)}',
                if (state.message != null) state.message!,
                if (state.nextRetryAt != null)
                  'Retrying ${relativeTime(state.nextRetryAt!, now: DateTime.now().subtract(const Duration(seconds: 1))).replaceAll(' ago', '')}',
              ].join('\n'),
            ),
            isThreeLine: state.message != null,
          ),
          SwitchListTile(
            title: const Text('Sync automatically'),
            subtitle: const Text(
              'After changes, when other devices change something, and when '
              'you reconnect.',
            ),
            value: ref.watch(preferencesProvider).autoSync,
            onChanged: (v) async {
              await ref.read(preferencesProvider).setAutoSync(v);
              ref.invalidate(syncControllerProvider);
            },
          ),
          OverflowBar(
            alignment: MainAxisAlignment.end,
            children: [
              TextButton(
                onPressed: () async {
                  final ok = await confirmAction(
                    context,
                    title: 'Stop syncing this folder?',
                    message:
                        'Local history stays here and the cloud copy is kept. '
                        'You can link it again later.',
                    confirm: 'Stop syncing',
                  );
                  if (ok) {
                    await ref.read(syncControllerProvider.notifier).unlink();
                  }
                },
                child: const Text('Stop syncing'),
              ),
              FilledButton.tonal(
                onPressed: state.phase == SyncPhase.syncing
                    ? null
                    : () => ref.read(syncControllerProvider.notifier).syncNow(),
                child: Text(
                  state.phase == SyncPhase.error ||
                          state.phase == SyncPhase.offline
                      ? 'Retry now'
                      : 'Sync now',
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _ConflictCard extends ConsumerWidget {
  const _ConflictCard({required this.state});
  final SyncState state;

  @override
  Widget build(BuildContext context, WidgetRef ref) => Card(
    margin: const EdgeInsets.fromLTRB(12, 12, 12, 0),
    color: Theme.of(context).colorScheme.tertiaryContainer,
    child: ListTile(
      leading: const Icon(Icons.call_split),
      title: Text(
        '${state.unreadConflicts.length} conflict branch'
        '${state.unreadConflicts.length == 1 ? '' : 'es'} created',
      ),
      subtitle: const Text(
        'Another device changed the same history. Both versions are kept as '
        'separate branches; nothing was overwritten.',
      ),
      trailing: TextButton(
        onPressed: () {
          ref.read(syncControllerProvider.notifier).markConflictsSeen();
          context.go(AppRoutes.history);
        },
        child: const Text('Review'),
      ),
    ),
  );
}

/// Last-round counters and session totals use confirmed uploads only.
class SyncReportCard extends StatelessWidget {
  const SyncReportCard({super.key, required this.report, required this.state});
  final SyncReport report;
  final SyncState state;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final total = state.totalDelta;
    Widget chip(IconData icon, String text) => Chip(
      avatar: Icon(icon, size: 16),
      label: Text(text),
      visualDensity: VisualDensity.compact,
    );
    return Card(
      margin: const EdgeInsets.fromLTRB(12, 12, 12, 0),
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('Last sync', style: Theme.of(context).textTheme.titleSmall),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 4,
              children: [
                chip(Icons.upload, '${report.pushed} sent'),
                chip(Icons.download, '${report.imported} received'),
                chip(
                  Icons.data_usage,
                  '${formatBytes(report.bytesUploaded)} up · '
                  '${formatBytes(report.bytesDownloaded)} down',
                ),
                if (report.deltaStats case final stats?) ...[
                  chip(
                    Icons.data_saver_on,
                    l10n.deltaSummary(
                      formatBytes(stats.logicalBytesChanged),
                      formatBytes(stats.uploadedBytes),
                    ),
                  ),
                  chip(
                    Icons.recycling,
                    l10n.deltaBreakdown(
                      formatBytes(stats.newChunkBytes),
                      formatBytes(stats.reusedChunkBytes),
                    ),
                  ),
                ],
                if (report.filesUpdated > 0)
                  chip(
                    Icons.description,
                    '${report.filesUpdated} files updated',
                  ),
                if (report.duplicates > 0)
                  chip(
                    Icons.copy_all,
                    '${report.duplicates} already on server',
                  ),
              ],
            ),
            const SizedBox(height: 8),
            if (report.importedStats case final incoming?
                when report.imported > 0)
              Text(
                l10n.deltaIncoming(
                  formatBytes(incoming.logicalBytesChanged),
                  formatBytes(incoming.newChunkBytes),
                  formatBytes(incoming.reusedChunkBytes),
                ),
              ),
            if (report.deltaStats != null)
              Text(
                l10n.deltaSession(
                  formatBytes(total.logicalBytesChanged),
                  formatBytes(total.newChunkBytes),
                  formatBytes(total.reusedChunkBytes),
                ),
              ),
            if (report.unavailableBlobs > 0)
              Text(l10n.deltaUnknown(report.unavailableBlobs)),
            Text(
              l10n.deltaTransfers(
                formatBytes(state.totalUploadedBytes),
                formatBytes(state.totalDownloadedBytes),
              ),
              style: Theme.of(context).textTheme.bodySmall,
            ),
            if (report.needsAttention.isNotEmpty) ...[
              const SizedBox(height: 8),
              Text(
                'Not updated because they have unsaved local edits or their '
                'content is not uploaded yet: '
                '${report.needsAttention.join(', ')}',
                style: TextStyle(color: Theme.of(context).colorScheme.error),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _MembersCard extends ConsumerWidget {
  const _MembersCard({required this.workspaceId});
  final String workspaceId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final members = ref.watch(cloudMembersProvider(workspaceId));
    final me = members.value?.where((m) => m.isMe).firstOrNull;
    return Card(
      margin: const EdgeInsets.fromLTRB(12, 12, 12, 0),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 8),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            ListTile(
              title: const Text('Members'),
              trailing: me?.role == 'owner'
                  ? TextButton.icon(
                      onPressed: () => _invite(context, ref),
                      icon: const Icon(Icons.person_add_alt),
                      label: const Text('Invite'),
                    )
                  : null,
            ),
            members.when(
              loading: () => const LinearProgressIndicator(),
              error: (e, _) => ListTile(title: Text(describeSyncError(e))),
              data: (list) => Column(
                children: [
                  for (final m in list)
                    ListTile(
                      dense: true,
                      leading: const Icon(Icons.person_outline),
                      title: Text(
                        '${m.displayName ?? m.email ?? m.userId}${m.isMe ? ' (you)' : ''}',
                      ),
                      trailing: Text(m.role),
                    ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _invite(BuildContext context, WidgetRef ref) async {
    final email = await promptText(
      context,
      title: 'Invite a member',
      label: 'Their account email',
      confirm: 'Invite as editor',
      validate: (v) => v.contains('@') ? null : 'Enter an email address',
    );
    if (email == null || !context.mounted) return;
    await runCoreAction(
      context,
      () => ref
          .read(cloudRepositoryProvider)!
          .inviteMember(workspaceId, email, 'editor'),
      success: 'Invited $email',
    );
    ref.invalidate(cloudMembersProvider(workspaceId));
  }
}

class _CloudWorkspacesCard extends ConsumerWidget {
  const _CloudWorkspacesCard({required this.linked});
  final String? linked;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final list = ref.watch(cloudWorkspacesProvider);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const ListTile(
          title: Text('Your cloud workspaces'),
          subtitle: Text(
            'Open one on this device to download its history and files into '
            'a new, empty folder.',
          ),
        ),
        list.when(
          loading: () => const LinearProgressIndicator(),
          error: (e, _) => ErrorState(
            message: describeSyncError(e),
            onRetry: () => ref.invalidate(cloudWorkspacesProvider),
          ),
          data: (items) => items.isEmpty
              ? const ListTile(title: Text('None yet.'))
              : Column(
                  children: [
                    for (final w in items)
                      ListTile(
                        leading: Icon(
                          w.id == linked
                              ? Icons.folder_special
                              : Icons.folder_outlined,
                        ),
                        title: Text(w.name),
                        subtitle: Text(
                          '${w.role}${w.id == linked ? ' · open here' : ''}',
                        ),
                        trailing: w.id == linked
                            ? null
                            : TextButton(
                                onPressed: () => _openHere(context, ref, w),
                                child: const Text('Open on this device'),
                              ),
                      ),
                  ],
                ),
        ),
      ],
    );
  }

  Future<void> _openHere(
    BuildContext context,
    WidgetRef ref,
    CloudWorkspace w,
  ) async {
    final picker = ref.read(workspacePickerProvider);
    final folder = picker.canPickFolder
        ? await picker.pickFolder()
        : await picker.defaultWorkspace();
    if (folder == null || !context.mounted) return;
    await ref.read(preferencesProvider).setLinkedWorkspaceId(folder, w.id);
    await ref.read(workspaceRootProvider.notifier).select(folder);
    ref.invalidate(linkedWorkspaceProvider);
    if (context.mounted) {
      showMessage(context, AppLocalizations.of(context).keyLinked);
      context.go(AppRoutes.sync);
    }
  }
}
