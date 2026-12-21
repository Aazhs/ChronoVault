// End-to-end sync (CV-10, milestone M3 shape) with two real native cores and
// the in-memory cloud server. Skipped when libchronovault is not built.
@TestOn('vm')
library;

import 'dart:io';

import 'package:chronovault/cloud/cloud_models.dart';
import 'package:chronovault/cloud/fake_cloud_repository.dart';
import 'package:chronovault/cloud/sync_engine.dart';
import 'package:chronovault/core/contracts/contracts.dart';
import 'package:chronovault/core/ffi/ffi_core_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:uuid/uuid.dart';

import '../core/ffi_core_service_test.dart' show findLibrary;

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
  final lib = findLibrary();
  final skip = lib == null ? 'libchronovault not built' : null;
  late Directory tmp;
  late FakeCloudServer server;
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
  }) async {
    final core = FfiCoreService(libraryPath: lib);
    cores.add(core);
    final root = p.join(tmp.path, name, 'ws');
    final state = p.join(tmp.path, name, 'state');
    Directory(root).createSync(recursive: true);
    Directory(state).createSync(recursive: true);
    final deviceId = const Uuid().v4();
    await core.open(
      workspaceRoot: root,
      stateDir: state,
      deviceId: deviceId,
      workspaceId: workspaceId,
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
    final engine = SyncEngine(
      core: core,
      cloud: cloud,
      cursors: InMemoryCursorStore(),
      workspaceRoot: root,
      stateDir: state,
    );
    return _Device(core, root, engine, cloud);
  }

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
  }, skip: skip);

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
    skip: skip,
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
  }, skip: skip);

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
  }, skip: skip);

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
  }, skip: skip);
}
