@TestOn('vm')
@Tags(['live'])
library;

import 'dart:async';
import 'dart:io';

import 'package:chronovault/app/providers.dart';
import 'package:chronovault/app/workspace_capture.dart';
import 'package:chronovault/cloud/cloud_providers.dart';
import 'package:chronovault/cloud/supabase_cloud_repository.dart';
import 'package:chronovault/core/contracts/contracts.dart';
import 'package:chronovault/core/ffi/ffi_core_service.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:supabase_flutter/supabase_flutter.dart';

void main() {
  // The watcher needs a lifecycle binding. The widget-test binding replaces
  // real HTTP with synthetic 400 responses, so use the app binding here.
  final binding = WidgetsFlutterBinding.ensureInitialized();
  binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
  final env = Platform.environment;
  test(
    'a named project syncs external and in-app edits automatically',
    () async {
      final tmp = await Directory.systemTemp.createTemp('cv_live_folder_');
      addTearDown(() => tmp.delete(recursive: true));
      String folder(String name) =>
          (Directory(p.join(tmp.path, name))..createSync()).path;

      Future<ProviderContainer> device() async {
        final client = SupabaseClient(
          env['SUPABASE_URL']!,
          env['SUPABASE_ANON_KEY']!,
        );
        final repo = SupabaseCloudRepository(client);
        final core = FfiCoreService();
        final container = ProviderContainer(
          overrides: [
            cloudRepositoryProvider.overrideWithValue(repo),
            coreServiceProvider.overrideWithValue(core),
            stateDirResolverProvider.overrideWithValue(
              (root) async => '$root-state',
            ),
            onlineProvider.overrideWith((_) => Stream.value(true)),
          ],
        );
        addTearDown(() async {
          await core.close();
          container.dispose();
          await core.dispose();
          await client.dispose();
        });
        await repo.signIn(
          email: env['CV_LIVE_EMAIL_A']!,
          password: env['CV_LIVE_PASSWORD']!,
        );
        // Keep the auth stream active just as the Files and Sync pages do.
        container.listen(syncControllerProvider, (_, _) {});
        return container;
      }

      // Observe completion without invoking sync. A previous idle round
      // cannot satisfy the wait for a new edit on disk.
      Future<void> waitForSync(
        ProviderContainer c,
        bool Function() ready,
      ) async {
        final done = Completer<void>();
        final subscription = c.listen(syncControllerProvider, (_, status) {
          if (done.isCompleted) return;
          if (status.phase == SyncPhase.error) {
            done.completeError(StateError(status.message ?? 'Sync failed'));
          } else if (status.phase == SyncPhase.idle &&
              status.lastSyncAt != null &&
              status.pending == 0 &&
              ready()) {
            done.complete();
          }
        }, fireImmediately: true);
        try {
          await done.future.timeout(const Duration(seconds: 40));
        } finally {
          subscription.close();
        }
      }

      printOnFailure('Opening the desktop account and project');
      final mac = await device();
      final controller = mac.read(syncControllerProvider.notifier);
      await controller.connectAccountFolder(folder('default'));
      final original = mac.read(linkedWorkspaceProvider);
      final project = folder('minak');
      final source = File(p.join(project, 'lib', 'main.dart'));
      source.parent.createSync();
      source.writeAsStringSync('first version');
      await controller.createWorkspaceFromFolder(project, 'minak');
      await waitForSync(mac, () => true);
      printOnFailure('Discovering the desktop project from a second session');
      final phone = await device();
      final workspaces = phone.listen(
        cloudWorkspacesProvider.future,
        (_, _) {},
      );
      final list = await workspaces.read().timeout(const Duration(seconds: 30));
      final id = list.singleWhere((w) => w.name == 'minak').id;
      expect(id, isNot(original));
      printOnFailure('Opening and downloading the project');
      final copy = folder('phone');
      expect(
        await phone
            .read(syncControllerProvider.notifier)
            .connectAccountFolder(copy, workspaceId: id),
        WorkspaceKeyPhase.unlocked,
      );
      final downloaded = File(p.join(copy, 'lib', 'main.dart'));
      await waitForSync(
        phone,
        () =>
            downloaded.existsSync() &&
            downloaded.readAsStringSync() == 'first version',
      );

      printOnFailure('Capturing an external desktop edit');
      final watching = Completer<void>();
      mac.listen(workspaceCaptureProvider, (_, state) {
        if (state.status.running && !watching.isCompleted) watching.complete();
      }, fireImmediately: true);
      await watching.future.timeout(const Duration(seconds: 10));
      source.writeAsStringSync('desktop edit');
      await waitForSync(
        phone,
        () => downloaded.readAsStringSync() == 'desktop edit',
      );
      expect(
        (await mac.read(stackStateProvider.future)).undo.first.path,
        'lib/main.dart',
      );
      printOnFailure('Sending an edit back to the desktop');
      await phone
          .read(coreServiceProvider)
          .execute(OperationRequest.edit('lib/main.dart', 'phone edit'));
      await waitForSync(mac, () => source.readAsStringSync() == 'phone edit');
      expect(mac.read(syncControllerProvider).unreadConflicts, isEmpty);
      expect(phone.read(syncControllerProvider).unreadConflicts, isEmpty);
    },
    skip: env['CV_LIVE_FOLDER_ONLY'] == '1' && env['CV_LIVE_SUPABASE'] == '1'
        ? null
        : 'Run with CV_LIVE_FOLDER_ONLY=1 through scripts/live_smoke.sh',
    timeout: const Timeout(Duration(minutes: 3)),
  );
}
