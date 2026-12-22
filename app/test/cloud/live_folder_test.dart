@TestOn('vm')
@Tags(['live'])
library;

import 'dart:io';

import 'package:chronovault/app/providers.dart';
import 'package:chronovault/cloud/cloud_providers.dart';
import 'package:chronovault/cloud/supabase_cloud_repository.dart';
import 'package:chronovault/core/contracts/contracts.dart';
import 'package:chronovault/core/ffi/ffi_core_service.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:supabase_flutter/supabase_flutter.dart';

void main() {
  final env = Platform.environment;
  test(
    'a second session opens a named project and downloads its files',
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
        await container.read(preferencesProvider).setAutoSync(false);
        // Keep the auth stream active just as the Files and Sync pages do.
        container.listen(syncControllerProvider, (_, _) {});
        return container;
      }

      Future<void> sync(ProviderContainer c) async {
        await c.read(syncControllerProvider.notifier).syncNow();
        final status = c.read(syncControllerProvider);
        expect(status.phase, SyncPhase.idle, reason: status.message);
        expect(status.lastSyncAt, isNotNull);
        expect(status.pending, 0);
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
      await sync(mac);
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
      await sync(phone);
      expect(
        File(p.join(copy, 'lib', 'main.dart')).readAsStringSync(),
        'first version',
      );
      printOnFailure('Sending an edit back to the desktop');
      await phone
          .read(coreServiceProvider)
          .execute(OperationRequest.edit('lib/main.dart', 'phone edit'));
      await sync(phone);
      await sync(mac);
      expect(source.readAsStringSync(), 'phone edit');
    },
    skip: env['CV_LIVE_FOLDER_ONLY'] == '1' && env['CV_LIVE_SUPABASE'] == '1'
        ? null
        : 'Run with CV_LIVE_FOLDER_ONLY=1 through scripts/live_smoke.sh',
    timeout: const Timeout(Duration(minutes: 3)),
  );
}
