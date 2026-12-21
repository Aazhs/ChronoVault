// End-to-end sync (CV-10, milestone M3 shape) with two real native cores and
// the in-memory cloud server.
@TestOn('vm')
library;

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:chronovault/app/providers.dart';
import 'package:chronovault/cloud/cloud_models.dart';
import 'package:chronovault/cloud/cloud_providers.dart';
import 'package:chronovault/cloud/fake_cloud_repository.dart';
import 'package:chronovault/cloud/sync_engine.dart';
import 'package:chronovault/core/contracts/contracts.dart';
import 'package:chronovault/core/ffi/ffi_core_service.dart';
import 'package:chronovault/core/prefs/app_preferences.dart';
import 'package:chronovault/security/workspace_key.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:uuid/uuid.dart';

/// Fault injection at the adapter boundary, without a native encryption ABI.
class _FailingCipher implements WorkspaceCipher {
  _FailingCipher(this.delegate);
  final WorkspaceCipher delegate;

  @override
  String get workspaceId => delegate.workspaceId;
  @override
  String address(String hash) => delegate.address(hash);
  @override
  Future<Uint8List> open(Uint8List ciphertext, [String? context]) =>
      delegate.open(ciphertext, context);
  @override
  Future<Uint8List> seal(Uint8List bytes, [String? context]) =>
      throw const CoreException(CoreErrorCode.cryptoError);
}

class _Device {
  _Device(this.core, this.root, this.engine, this.cloud);
  final FfiCoreService core;
  final String root;
  final SyncEngine engine;
  final FakeCloudRepository cloud;

  String read(String path) => File(p.join(root, path)).readAsStringSync();
  bool exists(String path) => File(p.join(root, path)).existsSync();
}

void main() {
  late Directory tmp;
  late FakeCloudServer server;
  late String recovery;
  final cores = <FfiCoreService>[];

  setUp(() async {
    tmp = await Directory.systemTemp.createTemp('cv_sync_');
    server = FakeCloudServer();
  });
  tearDown(() async {
    for (final c in cores) {
      await c.dispose();
    }
    cores.clear();
    await tmp.delete(recursive: true);
  });

  Future<_Device> device(
    String name, {
    required String email,
    String? workspaceId,
    WorkspaceKey? nativeKey,
  }) async {
    final core = FfiCoreService();
    cores.add(core);
    final root = p.join(tmp.path, name, 'ws');
    final state = p.join(tmp.path, name, 'state');
    Directory(root).createSync(recursive: true);
    Directory(state).createSync(recursive: true);
    final deviceId = const Uuid().v4();
    final info = nativeKey == null
        ? await core.open(
            workspaceRoot: root,
            stateDir: state,
            deviceId: deviceId,
            workspaceId: workspaceId,
          )
        : await nativeKey.openEncrypted(
            core,
            workspaceRoot: root,
            stateDir: state,
            deviceId: deviceId,
          );
    final cloud = FakeCloudRepository(server);
    if (!server.passwords.containsKey(email)) {
      await cloud.signUp(email: email, password: 'password1');
    } else {
      await cloud.signIn(email: email, password: 'password1');
    }
    await cloud.registerDevice(
      deviceId: deviceId,
      name: name,
      platform: 'macos',
    );
    if (nativeKey != null) {
      recovery = nativeKey.exportRecovery();
    } else if (workspaceId == null) {
      recovery = (await WorkspaceKey.generate(info.workspaceId))
          .exportRecovery();
    }
    final engine = SyncEngine(
      cipher: AeadWorkspaceCipher(
        await WorkspaceKey.recover(info.workspaceId, recovery),
      ),
      core: core,
      cloud: cloud,
      cursors: InMemoryCursorStore(),
      workspaceRoot: root,
      stateDir: state,
    );
    return _Device(core, root, engine, cloud);
  }

  final cryptoError = throwsA(
    isA<CoreException>().having(
      (e) => e.code,
      'code',
      CoreErrorCode.cryptoError,
    ),
  );

  test(
    'encrypted open transfers historical CVB1 blobs through the real ABI',
    () async {
      final ws = const Uuid().v4();
      final key = await WorkspaceKey.generate(ws);
      final a = await device(
        'native-a',
        email: 'owner@example.test',
        nativeKey: key,
      );
      await a.cloud.createWorkspace(id: ws, name: 'W');
      final first = await a.core.execute(
        OperationRequest.create('x.txt', 'original'),
      );
      await a.core.execute(OperationRequest.edit('x.txt', 'replacement'));
      final upload = await a.engine.syncOnce(ws);
      expect(upload.blobsUploaded, 2);
      expect(upload.deltaStats!.newChunkBytes, 19);
      expect(upload.deltaStats!.uploadedBytes, 19 + 2 * 60);
      expect(upload.bytesUploaded, upload.deltaStats!.uploadedBytes);
      final hash = first.operation.afterHash!;
      final info = await a.core.blobInfo(hash);
      expect(info.keyId, key.metadata.id);
      expect(info.address, a.engine.cipher.address(hash));
      final object = server.blobs['$ws/${info.address}']!;
      expect(utf8.decode(await a.engine.cipher.open(object)), 'original');
      final b = await device(
        'native-b',
        email: 'owner@example.test',
        nativeKey: key,
      );
      object.last ^= 1;
      await expectLater(b.engine.syncOnce(ws), cryptoError);
      expect((await b.core.blobInfo(hash)).present, isFalse);
      expect(b.engine.cursors.pullCursor(ws), 0);
      object.last ^= 1;
      final pull = await b.engine.syncOnce(ws);
      expect(pull.importedStats!.logicalBytesChanged, 19);
      expect(pull.deltaStats!.logicalBytesChanged, 0);
      expect(b.read('x.txt'), 'replacement');
      await b.core.checkout(first.operation.versionId);
      expect(b.read('x.txt'), 'original');
      final saved = await b.core.workspaceInfo();
      await b.core.close();
      final wrong = await WorkspaceKey.generate(ws);
      await expectLater(
        wrong.openEncrypted(
          b.core,
          workspaceRoot: b.root,
          stateDir: saved.stateDir,
          deviceId: saved.deviceId,
        ),
        cryptoError,
      );
      expect(b.core.isOpen, isFalse);
      await key.openEncrypted(
        b.core,
        workspaceRoot: b.root,
        stateDir: saved.stateDir,
        deviceId: saved.deviceId,
      );
      expect(b.core.encryptedStore, isTrue);
    },
  );

  test('a linked native device waits for recovery, opens encrypted and closes on lock', () async {
    final a = await device('app-a', email: 'owner@example.test');
    final ws = (await a.core.workspaceInfo()).workspaceId;
    await a.cloud.createWorkspace(id: ws, name: 'W');
    await a.core.execute(OperationRequest.create('x.txt', 'from the adapter'));
    await a.engine.syncOnce(ws);
    final root = Directory(p.join(tmp.path, 'app-b'))..createSync();
    final state = p.join(tmp.path, 'app-b-state');
    final b = FfiCoreService();
    cores.add(b);
    final prefs = InMemoryAppPreferences(lastWorkspace: root.path);
    await prefs.setAutoSync(false);
    await prefs.setLinkedWorkspaceId(root.path, ws);
    final container = ProviderContainer(
      overrides: [
        preferencesProvider.overrideWithValue(prefs),
        coreServiceProvider.overrideWithValue(b),
        stateDirResolverProvider.overrideWithValue((_) async => state),
        cloudRepositoryProvider.overrideWithValue(a.cloud),
        onlineProvider.overrideWith((_) => Stream.value(true)),
      ],
    );
    addTearDown(container.dispose);
    container.listen(cloudUserProvider, (_, _) {});
    container.listen(coreSessionProvider, (_, _) {});
    await container
        .read(cloudUserProvider.future)
        .timeout(const Duration(seconds: 5));
    expect(await container.read(coreSessionProvider.future), isFalse);
    expect(await b.storedWorkspace(state), isNull);
    final keys = container.read(workspaceKeyProvider.notifier);
    final wrong = await WorkspaceKey.generate(ws);
    await expectLater(keys.importRecovery(wrong.exportRecovery()), cryptoError);
    await keys.importRecovery(recovery);
    expect(await container.read(coreSessionProvider.future), isTrue);
    expect(b.encryptedStore, isTrue);
    expect((await b.storedWorkspace(state))!.encrypted, isTrue);
    await container.read(syncControllerProvider.notifier).syncNow();
    expect(
      File(p.join(root.path, 'x.txt')).readAsStringSync(),
      'from the adapter',
    );
    final controller = container.read(syncControllerProvider.notifier);
    await b.execute(OperationRequest.create('first.txt', '123'));
    await controller.syncNow();
    await b.execute(OperationRequest.create('copy.txt', '123'));
    await controller.syncNow();
    final totals = container.read(syncControllerProvider);
    expect(
      totals.totalDelta,
      const DeltaStats(
        logicalBytesChanged: 6,
        newChunkBytes: 3,
        reusedChunkBytes: 3,
        uploadedBytes: 63,
      ),
    );
    expect(totals.totalUploadedBytes, 63);
    expect(totals.lastReport!.deltaStats!.reusedChunkBytes, 3);
    keys.lock();
    expect(await container.read(coreSessionProvider.future), isFalse);
    expect(b.isOpen, isFalse);
    await keys.unlock();
    expect(await container.read(coreSessionProvider.future), isTrue);
    expect(b.encryptedStore, isTrue);
    await b.close();
  });

  test(
    'fake storage, RPCs and realtime carry encrypted content and keyed names',
    () async {
      final a = await device('a', email: 'alice@example.test');
      final ws = (await a.core.workspaceInfo()).workspaceId;
      await a.cloud.createWorkspace(id: ws, name: 'W');
      const text = 'private file contents';
      final hash = sha256Of(utf8.encode(text));
      final address = a.engine.cipher.address(hash);
      final change = a.cloud.remoteChanges(ws).first;
      await a.core.execute(OperationRequest.create('private.txt', text));
      await a.core.execute(OperationRequest.create('duplicate.txt', text));
      final report = await a.engine.syncOnce(ws);
      await change.timeout(const Duration(seconds: 2));
      expect(report.blobsUploaded, 1);
      expect(server.blobs.keys.single, '$ws/$address');
      expect(report.bytesUploaded, server.blobs.values.single.length);
      final payload = latin1.decode(server.blobs.values.single);
      final wire = jsonEncode(
        server.operations.map((o) => o.$2.toJson()).toList(),
      );
      for (final secret in [
        text,
        'private.txt',
        'duplicate.txt',
        hash.substring(7),
        recovery,
      ]) {
        expect(payload, isNot(contains(secret)));
        expect(wire, isNot(contains(secret)));
      }
      expect(server.operations.first.$2.afterHash, 'sha256:$address');
    },
  );

  test(
    'multi-batch receipts count ciphertext overhead and reuse only once',
    () async {
      final a = await device('a', email: 'alice@example.test');
      final ws = (await a.core.workspaceInfo()).workspaceId;
      await a.cloud.createWorkspace(id: ws, name: 'W');
      final engine = SyncEngine(
        core: a.core,
        cloud: a.cloud,
        cipher: a.engine.cipher,
        cursors: a.engine.cursors,
        workspaceRoot: a.root,
        batchSize: 1,
      );
      await a.core.execute(OperationRequest.create('a', 'abc'));
      await a.core.execute(OperationRequest.create('b', 'abc'));
      final first = await engine.syncOnce(ws);
      expect(
        first.deltaStats,
        const DeltaStats(
          logicalBytesChanged: 6,
          newChunkBytes: 3,
          reusedChunkBytes: 3,
          uploadedBytes: 63,
        ),
      );
      expect(first.bytesUploaded, 63);
      expect((await engine.syncOnce(ws)).deltaStats, const DeltaStats());
      await a.core.execute(OperationRequest.create('c', 'abc'));
      final reused = await engine.syncOnce(ws);
      expect(
        reused.deltaStats,
        const DeltaStats(logicalBytesChanged: 3, reusedChunkBytes: 3),
      );
      expect(reused.bytesUploaded, 0);
      final address = server.blobs.keys.single.split('/').last;
      expect(await a.cloud.uploadBlob(ws, address, Uint8List(100)), isFalse);
      expect(server.blobs.values.single.length, 63);
    },
  );

  test('tamper fails before history import and a repaired download retries cleanly', () async {
    final a = await device('a', email: 'alice@example.test');
    final ws = (await a.core.workspaceInfo()).workspaceId;
    await a.cloud.createWorkspace(id: ws, name: 'W');
    await a.core.execute(OperationRequest.create('x.txt', 'verified'));
    await a.engine.syncOnce(ws);
    final b = await device('b', email: 'alice@example.test', workspaceId: ws);
    final blob = server.blobs.values.single;
    blob.last ^= 1;
    await expectLater(b.engine.syncOnce(ws), cryptoError);
    expect(b.engine.cursors.pullCursor(ws), 0);
    expect((await b.core.history()).versions, hasLength(1));
    expect(b.exists('x.txt'), isFalse);
    blob.last ^= 1;
    expect((await b.engine.syncOnce(ws)).imported, 1);
    expect(b.read('x.txt'), 'verified');
  });

  test(
    'failed cipher and wrong key never send or acknowledge queued edits',
    () async {
      final a = await device('a', email: 'alice@example.test');
      final ws = (await a.core.workspaceInfo()).workspaceId;
      await a.cloud.createWorkspace(id: ws, name: 'W');
      SyncEngine withCipher(WorkspaceCipher cipher) => SyncEngine(
        core: a.core,
        cloud: a.cloud,
        cursors: a.engine.cursors,
        workspaceRoot: a.root,
        cipher: cipher,
      );
      await a.core.execute(OperationRequest.create('x.txt', 'v1'));
      await expectLater(
        withCipher(_FailingCipher(a.engine.cipher)).syncOnce(ws),
        cryptoError,
      );
      expect(server.blobs, isEmpty);
      expect(server.operations, isEmpty);
      expect(await a.core.syncPending(), hasLength(1));
      await a.engine.syncOnce(ws);
      await a.core.execute(OperationRequest.edit('x.txt', 'v2'));
      final wrong = AeadWorkspaceCipher(await WorkspaceKey.generate(ws));
      await expectLater(withCipher(wrong).syncOnce(ws), cryptoError);
      expect(server.blobs, hasLength(1));
      expect(server.operations, hasLength(1));
      expect(await a.core.syncPending(), hasLength(1));
    },
  );

  test('history and file content flow between two devices', () async {
    final a = await device('a', email: 'alice@example.test');
    final ws = (await a.core.workspaceInfo()).workspaceId;
    await a.cloud.createWorkspace(id: ws, name: 'Notes');

    await a.core.execute(OperationRequest.create('notes/plan.md', '# Plan\n'));
    await a.core.execute(
      OperationRequest.edit('notes/plan.md', '# Plan\n- ship\n'),
    );
    await a.core.execute(OperationRequest.create('todo.txt', 'one\n'));
    await a.core.execute(OperationRequest.rename('todo.txt', 'tasks.txt'));
    final ra = await a.engine.syncOnce(ws);
    expect(ra.pushed, 4);
    expect(ra.rejected, isEmpty);
    expect(ra.blobsUploaded, greaterThanOrEqualTo(2));
    expect(await a.core.syncPending(), isEmpty);

    // Second device, same user, joins the workspace.
    final b = await device('b', email: 'alice@example.test', workspaceId: ws);
    final rb = await b.engine.syncOnce(ws);
    expect(rb.imported, 4);
    expect(rb.conflictBranches, isEmpty);
    expect(b.read('notes/plan.md'), '# Plan\n- ship\n');
    expect(b.read('tasks.txt'), 'one\n');
    expect(b.exists('todo.txt'), isFalse);
    expect((await b.core.history()).versions.length, 5);
    expect((await b.core.verify()).ok, isTrue);

    // B edits, A pulls the edit.
    await b.core.execute(OperationRequest.edit('tasks.txt', 'one\ntwo\n'));
    await b.core.execute(OperationRequest.delete('notes/plan.md'));
    expect((await b.engine.syncOnce(ws)).pushed, 2);
    final ra2 = await a.engine.syncOnce(ws);
    expect(ra2.imported, 2);
    expect(a.read('tasks.txt'), 'one\ntwo\n');
    expect(a.exists('notes/plan.md'), isFalse);

    // A second round is a no-op.
    final idle = await a.engine.syncOnce(ws);
    expect(idle.imported, 0);
    expect(idle.hasChanges, isFalse);
  });

  test(
    'divergent edits become a conflict branch, nothing is overwritten',
    () async {
      final a = await device('a', email: 'alice@example.test');
      final ws = (await a.core.workspaceInfo()).workspaceId;
      await a.cloud.createWorkspace(id: ws, name: 'W');
      await a.core.execute(OperationRequest.create('x.txt', 'base\n'));
      await a.engine.syncOnce(ws);
      final b = await device('b', email: 'alice@example.test', workspaceId: ws);
      await b.engine.syncOnce(ws);

      await a.core.execute(OperationRequest.edit('x.txt', 'from A\n'));
      await b.core.execute(OperationRequest.edit('x.txt', 'from B\n'));
      await a.engine.syncOnce(ws);
      final rb = await b.engine.syncOnce(ws);
      expect(rb.conflictBranches, hasLength(1));
      expect(b.read('x.txt'), 'from B\n'); // local work untouched
      final h = await b.core.history();
      expect(
        h.branches.where((x) => x.origin == BranchOrigin.conflict),
        hasLength(1),
      );
    },
  );

  test(
    'a fresh device verifies the first branch when two edits share a path',
    () async {
      final a = await device('a', email: 'alice@example.test');
      final ws = (await a.core.workspaceInfo()).workspaceId;
      await a.cloud.createWorkspace(id: ws, name: 'W');
      await a.core.execute(OperationRequest.create('x.txt', 'base'));
      await a.engine.syncOnce(ws);
      final b = await device('b', email: 'alice@example.test', workspaceId: ws);
      await b.engine.syncOnce(ws);
      await a.core.execute(OperationRequest.edit('x.txt', 'first'));
      await b.core.execute(OperationRequest.edit('x.txt', 'second'));
      await a.engine.syncOnce(ws);
      await b.engine.syncOnce(ws);
      final c = await device('c', email: 'alice@example.test', workspaceId: ws);
      final report = await c.engine.syncOnce(ws);
      expect(report.conflictBranches, hasLength(1));
      expect(report.needsAttention, isEmpty);
      expect(c.read('x.txt'), 'first');
    },
  );

  test(
    'rename followed by edit verifies the new content before moving files',
    () async {
      final a = await device('a', email: 'alice@example.test');
      final ws = (await a.core.workspaceInfo()).workspaceId;
      await a.cloud.createWorkspace(id: ws, name: 'W');
      await a.core.execute(OperationRequest.create('old.txt', 'v1'));
      await a.engine.syncOnce(ws);
      final b = await device('b', email: 'alice@example.test', workspaceId: ws);
      await b.engine.syncOnce(ws);
      await a.core.execute(OperationRequest.rename('old.txt', 'new.txt'));
      await a.core.execute(OperationRequest.edit('new.txt', 'v2'));
      await a.engine.syncOnce(ws);
      final report = await b.engine.syncOnce(ws);
      expect(report.needsAttention, isEmpty);
      expect(b.exists('old.txt'), isFalse);
      expect(b.read('new.txt'), 'v2');
    },
  );

  test('unrecorded local edits are never overwritten by sync', () async {
    final a = await device('a', email: 'alice@example.test');
    final ws = (await a.core.workspaceInfo()).workspaceId;
    await a.cloud.createWorkspace(id: ws, name: 'W');
    await a.core.execute(OperationRequest.create('x.txt', 'v1\n'));
    await a.engine.syncOnce(ws);
    final b = await device('b', email: 'alice@example.test', workspaceId: ws);
    await b.engine.syncOnce(ws);

    await a.core.execute(OperationRequest.edit('x.txt', 'v2\n'));
    await a.engine.syncOnce(ws);
    File(p.join(b.root, 'x.txt')).writeAsStringSync('typing…\n');
    final rb = await b.engine.syncOnce(ws);
    expect(rb.needsAttention, contains('x.txt'));
    expect(b.read('x.txt'), 'typing…\n');
  });

  test('viewers cannot push; members are invited by email', () async {
    final a = await device('a', email: 'alice@example.test');
    final ws = (await a.core.workspaceInfo()).workspaceId;
    await a.cloud.createWorkspace(id: ws, name: 'W');
    await a.core.execute(OperationRequest.create('x.txt', 'v1\n'));
    await a.engine.syncOnce(ws);

    final c = await device('c', email: 'carol@example.test', workspaceId: ws);
    await a.cloud.inviteMember(ws, 'carol@example.test', 'viewer');
    final rc = await c.engine.syncOnce(ws);
    expect(c.read('x.txt'), 'v1\n');
    expect(rc.imported, 1);
    await c.core.execute(OperationRequest.edit('x.txt', 'nope\n'));
    final rc2 = await c.engine.syncOnce(ws);
    expect(rc2.rejected.single.code, 'invalid_state');
    expect(await c.core.syncPending(), hasLength(1)); // kept for later
  });

  test('offline is reported as a retryable cloud error', () async {
    final a = await device('a', email: 'alice@example.test');
    final ws = (await a.core.workspaceInfo()).workspaceId;
    await a.cloud.createWorkspace(id: ws, name: 'W');
    await a.core.execute(OperationRequest.create('x.txt', 'v1\n'));
    server.offline = true;
    await expectLater(
      a.engine.syncOnce(ws),
      throwsA(isA<CloudException>().having((e) => e.offline, 'offline', true)),
    );
    expect(await a.core.syncPending(), hasLength(1));
    server.offline = false;
    expect((await a.engine.syncOnce(ws)).pushed, 1);
  });
}
