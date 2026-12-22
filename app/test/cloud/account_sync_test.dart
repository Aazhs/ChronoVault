@TestOn('vm')
library;

import 'dart:async';
import 'dart:io';

import 'package:chronovault/app/app.dart';
import 'package:chronovault/app/providers.dart';
import 'package:chronovault/app/workspace_capture.dart';
import 'package:chronovault/cloud/cloud_models.dart';
import 'package:chronovault/cloud/cloud_providers.dart';
import 'package:chronovault/cloud/fake_cloud_repository.dart';
import 'package:chronovault/core/contracts/contracts.dart';
import 'package:chronovault/core/ffi/ffi_core_service.dart';
import 'package:chronovault/security/account_key.dart';
import 'package:chronovault/security/workspace_key.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:uuid/uuid.dart';

// Simulate a suspended phone that missed the Realtime insert entirely.
class _SilentClient extends FakeCloudRepository {
  _SilentClient(super.server);

  @override
  Stream<void> remoteChanges(String workspaceId) => const Stream.empty();
}

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  const email = 'sync@example.test';
  const password = 'test password';
  late FakeCloudServer server;
  late Directory tmp;

  setUp(() async {
    server = FakeCloudServer();
    tmp = await Directory.systemTemp.createTemp('cv_account_');
    addTearDown(() => tmp.delete(recursive: true));
  });

  String folder(String name) =>
      (Directory(p.join(tmp.path, name))..createSync()).path;
  ProviderContainer device(FakeCloudRepository repo, {bool watch = true}) {
    final core = FfiCoreService();
    final c = ProviderContainer(
      overrides: [
        coreServiceProvider.overrideWithValue(core),
        cloudRepositoryProvider.overrideWithValue(repo),
        stateDirResolverProvider.overrideWithValue(
          (root) async => '$root-state',
        ),
        onlineProvider.overrideWith((_) => Stream.value(true)),
      ],
    );
    if (watch) {
      c.listen(syncControllerProvider, (_, _) {});
      c.listen(defaultWorkspaceProvider, (_, _) {});
    }
    addTearDown(() async {
      await core.close();
      c.dispose();
      await core.dispose();
    });
    return c;
  }

  Future<void> synced(ProviderContainer c) async {
    final done = Completer<void>();
    final sub = c.listen(syncControllerProvider, (_, value) {
      if (done.isCompleted) return;
      if (value.phase == SyncPhase.error) done.completeError(value.message!);
      if (value.lastSyncAt != null && value.phase == SyncPhase.idle) {
        done.complete();
      }
    }, fireImmediately: true);
    await done.future.timeout(const Duration(seconds: 10));
    sub.close();
  }

  test('setup before a screen mounts requires a signed-in account', () async {
    final repo = FakeCloudRepository(server);
    final c = device(repo, watch: false);
    final root = folder('early');
    final sync = c.read(syncControllerProvider.notifier);
    await expectLater(
      sync.connectAccountFolder(root),
      throwsA(isA<CloudException>()),
    );
    expect(c.read(workspaceRootProvider), isNull);
    await repo.signUp(email: email, password: password);
    await c.read(preferencesProvider).setAutoSync(false);
    expect(
      await sync.connectAccountFolder(root).timeout(const Duration(seconds: 3)),
      WorkspaceKeyPhase.unlocked,
    );
    expect(c.read(linkedWorkspaceProvider), server.workspaceNames.keys.single);
  });

  test(
    'first and second devices auto-sync through the same encrypted workspace',
    () async {
      final a = FakeCloudRepository(server);
      await a.signUp(email: email, password: password);
      final first = device(a);
      final controller = first.read(syncControllerProvider.notifier);
      expect(
        await controller.connectAccountFolder(folder('a')),
        WorkspaceKeyPhase.unlocked,
      );
      await synced(first);
      final core = first.read(coreServiceProvider) as FfiCoreService;
      expect(core.encryptedStore, isTrue);
      final recovery = first
          .read(workspaceKeyProvider.notifier)
          .exportRecovery();
      expect(server.envelopes.values.single, isNot(contains(recovery)));
      await core.execute(OperationRequest.create('hello.txt', 'hello from A'));
      await controller.syncNow();
      final b = FakeCloudRepository(server);
      await b.signIn(email: email, password: password);
      final second = device(b);
      final root = folder('b');
      final ws = first.read(linkedWorkspaceProvider);
      expect((await second.read(defaultWorkspaceProvider.future))?.id, ws);
      expect(
        await second
            .read(syncControllerProvider.notifier)
            .connectAccountFolder(root),
        WorkspaceKeyPhase.unlocked,
      );
      await synced(second);
      expect(server.workspaceNames, hasLength(1));
      expect(second.read(linkedWorkspaceProvider), ws);
      expect(
        second.read(workspaceKeyProvider.notifier).exportRecovery(),
        recovery,
      );
      expect(
        (second.read(coreServiceProvider) as FfiCoreService).encryptedStore,
        isTrue,
      );
      expect(
        File(p.join(root, 'hello.txt')).readAsStringSync(),
        'hello from A',
      );
      await second.read(coreServiceProvider).close();
      await b.signOut();
      await second.pump();
      expect(await b.accountKey, isNull);
      expect(second.read(workspaceKeyProvider), WorkspaceKeyPhase.setup);
    },
  );

  test('a named project opens on a second device beside the default', () async {
    final a = FakeCloudRepository(server);
    await a.signUp(email: email, password: password);
    final first = device(a);
    final desktop = first.read(syncControllerProvider.notifier);
    final original = folder('default');
    await desktop.connectAccountFolder(original);
    await synced(first);
    final initialId = first.read(linkedWorkspaceProvider)!;
    final source = folder('minak');
    final file = File(p.join(source, 'lib', 'main.dart'));
    file.parent.createSync();
    file.writeAsStringSync('record this file');
    await desktop.createWorkspaceFromFolder(source, ' minak ');
    await synced(first);
    final id = first.read(linkedWorkspaceProvider)!;
    expect(id, isNot(initialId));
    expect(server.workspaceNames[id], 'minak');
    expect(server.envelopes, hasLength(2));
    expect(
      first.read(preferencesProvider).linkedWorkspaceId(original),
      initialId,
    );
    expect(first.read(syncControllerProvider).pending, 0);

    final b = FakeCloudRepository(server);
    await b.signIn(email: email, password: password);
    final second = device(b);
    final phone = second.read(syncControllerProvider.notifier);
    final home = folder('home');
    await phone.connectAccountFolder(home);
    await synced(second);
    expect(second.read(linkedWorkspaceProvider), initialId);
    final project = (await second.read(cloudWorkspacesProvider.future))
        .singleWhere((w) => w.name == 'minak');
    final copy = folder('phone');
    expect(
      await phone.connectAccountFolder(copy, workspaceId: project.id),
      WorkspaceKeyPhase.unlocked,
    );
    await synced(second);
    final downloaded = File(p.join(copy, 'lib', 'main.dart'));
    expect(downloaded.readAsStringSync(), 'record this file');
    expect(File(p.join(home, 'lib', 'main.dart')).existsSync(), isFalse);
    await phone.connectAccountFolder(home, workspaceId: initialId);
    await synced(second);
    await phone.connectAccountFolder(copy, workspaceId: project.id);
    await synced(second);
    expect(downloaded.readAsStringSync(), 'record this file');
    expect(server.workspaceNames, hasLength(2));
  });

  test('resume catches a missed external save without manual sync', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    final a = FakeCloudRepository(server);
    await a.signUp(email: email, password: password);
    final desktop = device(a);
    final project = folder('minak');
    final source = File(p.join(project, 'main.dart'))..writeAsStringSync('old');
    await desktop
        .read(syncControllerProvider.notifier)
        .createWorkspaceFromFolder(project, 'minak');
    await synced(desktop);
    final b = _SilentClient(server);
    await b.signIn(email: email, password: password);
    final phone = device(b);
    phone.listen(syncLifecycleProvider, (_, _) {});
    final copy = folder('phone');
    await phone
        .read(syncControllerProvider.notifier)
        .connectAccountFolder(
          copy,
          workspaceId: desktop.read(linkedWorkspaceProvider),
        );
    await synced(phone);
    final downloaded = File(p.join(copy, 'main.dart'));
    expect(downloaded.readAsStringSync(), 'old');

    void hide() {
      binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    }

    void resume() {
      binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    }

    addTearDown(
      () => binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed),
    );
    hide();
    // Start the independent desktop watcher after the simulated phone sleeps.
    final watching = Completer<void>();
    desktop.listen(workspaceCaptureProvider, (_, state) {
      if (!watching.isCompleted && state.status.running) watching.complete();
    });
    await watching.future.timeout(const Duration(seconds: 10));
    final uploaded = Completer<void>();
    desktop.listen(syncControllerProvider, (_, state) {
      if (!uploaded.isCompleted &&
          server.operations.length == 2 &&
          state.lastReport?.pushed == 1 &&
          state.pending == 0 &&
          state.phase == SyncPhase.idle) {
        uploaded.complete();
      }
    });
    source.writeAsStringSync('from editor');
    await uploaded.future.timeout(const Duration(seconds: 15));
    expect(
      (await desktop.read(stackStateProvider.future)).undo.single.path,
      'main.dart',
    );
    expect(downloaded.readAsStringSync(), 'old');

    final prefs = phone.read(preferencesProvider);
    await prefs.setAutoSync(false);
    resume();
    await Future<void>.delayed(const Duration(milliseconds: 200));
    expect(downloaded.readAsStringSync(), 'old');
    hide();
    await prefs.setAutoSync(true);
    final received = Completer<void>();
    phone.listen(syncControllerProvider, (_, state) {
      if (!received.isCompleted &&
          state.phase == SyncPhase.idle &&
          state.lastReport?.imported == 1) {
        received.complete();
      }
    });
    resume();
    await received.future.timeout(const Duration(seconds: 10));
    expect(downloaded.readAsStringSync(), 'from editor');
  });

  test('sync an existing local folder without replacing its history', () async {
    final repo = FakeCloudRepository(server);
    await repo.signUp(email: email, password: password);
    final c = device(repo);
    final root = folder('existing');
    await c.read(workspaceRootProvider.notifier).select(root);
    await c.read(coreSessionProvider.future);
    final core = c.read(coreServiceProvider);
    await core.execute(OperationRequest.create('README.md', 'local'));
    final before = await core.workspaceInfo();
    final controller = c.read(syncControllerProvider.notifier);
    server.offline = true;
    await expectLater(
      controller.createWorkspaceFromFolder(root, 'Existing'),
      throwsA(isA<CloudException>()),
    );
    expect(c.read(linkedWorkspaceProvider), isNull);
    server.offline = false;
    await controller.createWorkspaceFromFolder(root, 'Existing');
    await synced(c);
    expect(c.read(linkedWorkspaceProvider), before.workspaceId);
    expect((await core.workspaceInfo()).versionCount, before.versionCount);
    expect(File(p.join(root, 'README.md')).readAsStringSync(), 'local');
    expect(server.envelopes, hasLength(1));
  });

  test(
    'an onboarded empty folder can join the account workspace safely',
    () async {
      final owner = FakeCloudRepository(server);
      await owner.signUp(email: email, password: password);
      final first = device(owner);
      final firstRoot = folder('owner');
      await first.read(workspaceRootProvider.notifier).select(firstRoot);
      await first.read(onboardingDoneProvider.notifier).complete();
      await first.read(coreSessionProvider.future);
      await first
          .read(syncControllerProvider.notifier)
          .connectAccountFolder(firstRoot);

      final secondRepo = FakeCloudRepository(server);
      await secondRepo.signIn(email: email, password: password);
      final second = device(secondRepo);
      final secondRoot = folder('second');
      await second.read(workspaceRootProvider.notifier).select(secondRoot);
      await second.read(onboardingDoneProvider.notifier).complete();
      await second.read(coreSessionProvider.future);
      expect(
        (second.read(coreServiceProvider) as FfiCoreService).encryptedStore,
        isFalse,
      );

      await second
          .read(syncControllerProvider.notifier)
          .connectAccountFolder(secondRoot);
      await synced(second);
      expect(
        (second.read(coreServiceProvider) as FfiCoreService).encryptedStore,
        isTrue,
      );
      expect(
        second.read(linkedWorkspaceProvider),
        first.read(linkedWorkspaceProvider),
      );
    },
  );

  test(
    'cold restart repairs stale link using the encrypted store identity',
    () async {
      final repo = FakeCloudRepository(server);
      await repo.signUp(email: email, password: password);
      final root = folder('cold');
      final initial = device(repo);
      final controller = initial.read(syncControllerProvider.notifier);
      await controller.createWorkspaceFromFolder(root, 'Project');
      await synced(initial);
      final core = initial.read(coreServiceProvider);
      await core.execute(OperationRequest.create('important.txt', 'keep me'));
      await controller.syncNow();
      final original = await core.workspaceInfo();
      await core.close();
      final restarted = device(repo, watch: false);
      final wrong = const Uuid().v4();
      await repo.createWorkspace(id: wrong, name: 'Other');
      await restarted
          .read(preferencesProvider)
          .setLinkedWorkspaceId(root, wrong);
      await restarted.read(workspaceRootProvider.notifier).select(root);
      await synced(restarted);
      expect(restarted.read(linkedWorkspaceProvider), original.workspaceId);
      final reopened = await restarted
          .read(coreServiceProvider)
          .workspaceInfo();
      expect(reopened.head, original.head);
      expect(File(p.join(root, 'important.txt')).readAsStringSync(), 'keep me');
    },
  );

  test(
    'stopping sync keeps local files available until explicitly resumed',
    () async {
      final repo = FakeCloudRepository(server);
      await repo.signUp(email: email, password: password);
      final root = folder('stopped');
      final c = device(repo);
      final controller = c.read(syncControllerProvider.notifier);
      await controller.createWorkspaceFromFolder(root, 'Project');
      await synced(c);
      final id = c.read(linkedWorkspaceProvider);
      await controller.unlink();
      await c.pump();
      expect(await c.read(accountSyncBootstrapProvider.future), isNull);
      expect(c.read(linkedWorkspaceProvider), isNull);
      expect(c.read(syncControllerProvider).phase, SyncPhase.notLinked);
      await c.read(workspaceKeyProvider.notifier).unlock();
      expect(await c.read(coreSessionProvider.future), isTrue);
      await c
          .read(coreServiceProvider)
          .execute(OperationRequest.create('offline.txt', 'local'));
      await controller.syncNow();
      expect(server.operations, isEmpty);
      await controller.connectAccountFolder(root);
      await synced(c);
      expect(c.read(linkedWorkspaceProvider), id);
      expect(server.operations, hasLength(1));
    },
  );

  test(
    'a skipped local edit surfaces a warning in the main sync status',
    () async {
      final a = FakeCloudRepository(server);
      await a.signUp(email: email, password: password);
      final first = device(a);
      final desktop = first.read(syncControllerProvider.notifier);
      await desktop.connectAccountFolder(folder('sender'));
      await synced(first);
      final core = first.read(coreServiceProvider);
      await core.execute(OperationRequest.create('file.txt', 'base'));
      await desktop.syncNow();
      final b = FakeCloudRepository(server);
      await b.signIn(email: email, password: password);
      final second = device(b);
      final root = folder('recipient');
      final phone = second.read(syncControllerProvider.notifier);
      await phone.connectAccountFolder(root);
      await synced(second);
      final file = File(p.join(root, 'file.txt'));
      file.writeAsStringSync('outside');
      await core.execute(OperationRequest.edit('file.txt', 'incoming'));
      await desktop.syncNow();
      await phone.syncNow();
      final status = second.read(syncControllerProvider);
      expect(status.phase, SyncPhase.error);
      expect(status.message, contains('file.txt'));
      expect(file.readAsStringSync(), 'outside');
    },
  );

  test('repairs a stale linked workspace on the next sync', () async {
    final repo = FakeCloudRepository(server);
    await repo.signUp(email: email, password: password);
    final c = device(repo);
    await c.read(preferencesProvider).setAutoSync(false);
    final root = folder('stale-link');
    await c.read(workspaceRootProvider.notifier).select(root);
    await c.read(onboardingDoneProvider.notifier).complete();
    await c.read(coreSessionProvider.future);
    final controller = c.read(syncControllerProvider.notifier);
    await controller.connectAccountFolder(root);
    final old = c.read(linkedWorkspaceProvider)!;

    final replacement = const Uuid().v4();
    await repo.createWorkspace(id: replacement, name: 'Replacement');
    final replacementKey = await WorkspaceKey.generate(replacement);
    final account = await repo.accountKey;
    server.envelopes[(repo.currentUser!.id, replacement)] = await account!.wrap(
      replacementKey,
    );
    // Make the replacement workspace the account default while retaining the
    // old local workspace in the untouched folder.
    server.created[old] = DateTime.utc(2030);
    await c.read(linkedWorkspaceProvider.notifier).set(replacement);

    await controller.syncNow();
    await Future<void>.delayed(const Duration(milliseconds: 200));

    expect(c.read(linkedWorkspaceProvider), replacement);
    final info = await (c.read(coreServiceProvider) as FfiCoreService)
        .workspaceInfo();
    expect(info.workspaceId, replacement);
  });

  test(
    'legacy links take priority and only recovery unlocks a missing key',
    () async {
      final repo = FakeCloudRepository(server);
      await repo.signUp(email: email, password: password);
      final old = const Uuid().v4();
      final other = const Uuid().v4();
      await repo.createWorkspace(id: old, name: 'Z');
      await repo.createWorkspace(id: other, name: 'A');
      server.created[old] = DateTime.utc(2020);
      final c = device(repo);
      final root = folder('old');
      await c.read(preferencesProvider).setLinkedWorkspaceId(root, other);
      await c.read(preferencesProvider).setAutoSync(false);
      expect((await c.read(defaultWorkspaceProvider.future))?.id, old);
      final controller = c.read(syncControllerProvider.notifier);
      expect(
        await controller.connectAccountFolder(root),
        WorkspaceKeyPhase.needsRecovery,
      );
      expect(c.read(linkedWorkspaceProvider), other);
      expect(server.envelopes, isEmpty);
      await expectLater(
        controller.connectAccountFolder(root, workspaceId: old),
        throwsA(isA<CloudException>()),
      );
      final key = await WorkspaceKey.generate(other);
      await c
          .read(workspaceKeyProvider.notifier)
          .importRecovery(key.exportRecovery());
      expect(c.read(workspaceKeyProvider), WorkspaceKeyPhase.unlocked);
      expect(server.deviceOwners, isEmpty);
    },
  );

  test('offline discovery leaves the folder untouched and retry excludes invitations', () async {
    final owner = FakeCloudRepository(server);
    final repo = FakeCloudRepository(server);
    await owner.signUp(email: 'other@example.test', password: password);
    await repo.signUp(email: email, password: password);
    final shared = const Uuid().v4();
    await owner.createWorkspace(id: shared, name: 'Shared');
    await owner.inviteMember(shared, email, 'editor');
    final c = device(repo);
    final controller = c.read(syncControllerProvider.notifier);
    final root = folder('offline');
    server.offline = true;
    await expectLater(
      controller.connectAccountFolder(root),
      throwsA(isA<CloudException>().having((e) => e.offline, 'offline', true)),
    );
    expect(c.read(workspaceRootProvider), isNull);
    expect(c.read(preferencesProvider).linkedWorkspaceId(root), isNull);
    server.offline = false;
    expect(await c.read(defaultWorkspaceProvider.future), isNull);
    await controller.connectAccountFolder(root);
    await synced(c);
    expect(c.read(linkedWorkspaceProvider), isNot(shared));
    expect(server.workspaceNames, hasLength(2));
  });

  test('real password envelope binds the workspace and rejects changed credentials', () async {
    final key = await WorkspaceKey.generate('one');
    final account = await AccountKey.derive('member', password);
    final envelope = await account.wrap(key);
    final second = await AccountKey.derive('member', password);
    expect(await second.unwrap('one', envelope), key.exportRecovery());
    expect(await second.unwrap('two', envelope), isNull);
    expect(
      await (await AccountKey.derive(
        'member',
        'changed',
      )).unwrap('one', envelope),
      isNull,
    );
  });
}
