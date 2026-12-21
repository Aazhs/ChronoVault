// Integration tests for the FFI adapter against the real native core.
//
// Needs a built libchronovault. Found via CHRONOVAULT_LIB, or the repo build
// folders (`cmake --build build --target chronovault`). Skipped otherwise.
@TestOn('vm')
library;

import 'dart:convert';
import 'dart:io';

import 'package:chronovault/core/contracts/contracts.dart';
import 'package:chronovault/core/core_service.dart';
import 'package:chronovault/core/ffi/ffi_core_service.dart';
import 'package:chronovault/core/ffi/native_bindings.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:uuid/uuid.dart';

String? findLibrary() {
  final env = Platform.environment['CHRONOVAULT_LIB'];
  if (env != null && File(env).existsSync()) return env;
  final repo = p.normalize(p.join(Directory.current.path, '..'));
  for (final dir in ['build', 'build-debug', 'build-release', 'build-pr3']) {
    final f = p.join(repo, dir, 'bin', nativeLibraryFileName());
    if (File(f).existsSync()) return f;
  }
  return null;
}

void main() {
  final lib = findLibrary();
  final skip = lib == null
      ? 'libchronovault not built (set CHRONOVAULT_LIB or build the '
            'chronovault target)'
      : null;

  late Directory tmp;
  final services = <FfiCoreService>[];

  setUp(() async {
    tmp = await Directory.systemTemp.createTemp('cv_ffi_');
  });

  tearDown(() async {
    for (final s in services) {
      await s.dispose();
    }
    services.clear();
    await tmp.delete(recursive: true);
  });

  Future<(FfiCoreService, WorkspaceInfo)> openService(
    String name, {
    String? workspaceId,
    String? deviceId,
  }) async {
    final s = FfiCoreService(libraryPath: lib);
    services.add(s);
    final root = Directory(p.join(tmp.path, name, 'ws'))
      ..createSync(recursive: true);
    final state = Directory(p.join(tmp.path, name, 'state'))
      ..createSync(recursive: true);
    final info = await s.open(
      workspaceRoot: root.path,
      stateDir: state.path,
      deviceId: deviceId ?? const Uuid().v4(),
      workspaceId: workspaceId,
    );
    return (s, info);
  }

  Future<String> text(CoreService s, String path) async =>
      utf8.decode(await s.readFile(path));

  Matcher coreError(CoreErrorCode code) =>
      throwsA(isA<CoreException>().having((e) => e.code, 'code', code));

  test('open returns workspace info', () async {
    final (s, info) = await openService('a');
    expect(s.isOpen, isTrue);
    expect(info.versionCount, 1);
    expect(info.head, info.rootVersionId);
    expect(await s.listFiles(), isEmpty);
    expect((await s.verify()).ok, isTrue);
  }, skip: skip);

  test('execute, undo, redo and stacks', () async {
    final (s, _) = await openService('a');
    final events = <CoreEvent>[];
    final sub = s.events.listen(events.add);
    final created = await s.execute(
      OperationRequest.create('notes/a.md', 'one\n'),
    );
    expect(created.operation.kind, OperationKind.create);
    expect(created.operation.parentVersionId, isNull);
    expect(created.operation.versionHash, startsWith('sha256:'));
    await s.execute(OperationRequest.edit('notes/a.md', 'two\n'));
    expect(await text(s, 'notes/a.md'), 'two\n');

    final undone = await s.undo();
    expect(undone.stacks.canRedo, isTrue);
    expect(await text(s, 'notes/a.md'), 'one\n');
    await s.redo();
    expect(await text(s, 'notes/a.md'), 'two\n');
    final stacks = await s.stackState();
    expect(stacks.undo.length, 2);
    expect((await s.listFiles()).single.path, 'notes/a.md');
    await sub.cancel();
    expect(events.whereType<CoreStateChanged>().map((e) => e.reason), [
      'execute',
      'execute',
      'undo',
      'redo',
    ]);
  }, skip: skip);

  test('errors map to CoreException codes', () async {
    final (s, _) = await openService('a');
    await expectLater(s.undo(), coreError(CoreErrorCode.stackUnderflow));
    await expectLater(
      s.execute(OperationRequest.create('../escape.txt', 'x')),
      coreError(CoreErrorCode.pathOutsideWorkspace),
    );
    await s.execute(OperationRequest.create('a.txt', 'x'));
    await expectLater(
      s.execute(OperationRequest.create('a.txt', 'y')),
      coreError(CoreErrorCode.alreadyExists),
    );
    await expectLater(
      s.readFile('../x'),
      coreError(CoreErrorCode.pathOutsideWorkspace),
    );
  }, skip: skip);

  test('branches, checkout, compare and restore', () async {
    final (s, _) = await openService('a');
    final v1 = await s.execute(OperationRequest.create('a.txt', 'a\nb\nc\n'));
    final v2 = await s.execute(OperationRequest.edit('a.txt', 'a\nB\nc\n'));

    final cmp = await s.compare(v1.operation.versionId, v2.operation.versionId);
    final change = cmp.changedFiles.single;
    expect(change.status, FileStatus.modified);
    expect(change.hunks!.single.lines, containsAll(['-b', '+B']));

    final branch = await s.createBranch(
      'experiment',
      fromVersionId: v1.operation.versionId,
    );
    var h = await s.history();
    expect(h.branchById(h.currentBranch)!.name, 'main'); // does not switch
    final progress = <ProgressEvent>[];
    await s.checkout(branch.headVersionId, onProgress: progress.add);
    expect(await text(s, 'a.txt'), 'a\nb\nc\n');
    expect(progress, isNotEmpty);
    h = await s.history();
    expect(h.head, v1.operation.versionId);

    await s.checkout(v2.operation.versionId);
    final op = await s.restore(v1.operation.versionId, path: 'a.txt');
    expect(op.kind, OperationKind.restore);
    expect(await text(s, 'a.txt'), 'a\nb\nc\n');
    await expectLater(
      s.restore(v1.operation.versionId, path: 'a.txt'),
      coreError(CoreErrorCode.invalidState),
    );
  }, skip: skip);

  test('checkout refuses to overwrite unrecorded edits', () async {
    final (s, info) = await openService('a');
    final v1 = await s.execute(OperationRequest.create('a.txt', '1'));
    await s.execute(OperationRequest.edit('a.txt', '2'));
    File(p.join(info.workspaceRoot, 'a.txt')).writeAsStringSync('dirty');
    await expectLater(
      s.checkout(v1.operation.versionId),
      coreError(CoreErrorCode.conflict),
    );
    expect(
      File(p.join(info.workspaceRoot, 'a.txt')).readAsStringSync(),
      'dirty',
    );
  }, skip: skip);

  test('snapshot with progress and cancellation', () async {
    final (s, _) = await openService('a');
    for (var i = 0; i < 5; i++) {
      await s.execute(OperationRequest.create('f$i.txt', 'content $i\n'));
    }
    final events = <ProgressEvent>[];
    final manifest = await s.snapshot(onProgress: events.add);
    expect(manifest.entries.length, 5);
    expect(manifest.manifestHash, startsWith('sha256:'));

    final cancel = CancelToken()..cancel();
    await expectLater(
      s.snapshot(cancel: cancel),
      coreError(CoreErrorCode.cancelled),
    );
  }, skip: skip);

  test('two devices: pending, ack and import into a shared root', () async {
    final (a, infoA) = await openService('a');
    final (b, infoB) = await openService('b', workspaceId: infoA.workspaceId);
    expect(infoB.rootVersionId, infoA.rootVersionId);

    await a.execute(OperationRequest.create('shared.txt', 'hi\n'));
    final pending = await a.syncPending();
    expect(pending.single.operation.path, 'shared.txt');

    final result = await b.syncImport([for (final q in pending) q.operation]);
    expect(result.imported, 1);
    final hb = await b.history();
    expect(hb.versions.length, 2);

    await a.syncAck([pending.single.operation.id]);
    expect(await a.syncPending(), isEmpty);
    expect((await a.workspaceInfo()).pendingCount, 0);

    // Re-import is idempotent.
    final again = await b.syncImport([pending.single.operation]);
    expect(again.imported, 0);
  }, skip: skip);

  test('divergent edits become a conflict branch', () async {
    final (a, infoA) = await openService('a');
    final (b, _) = await openService('b', workspaceId: infoA.workspaceId);
    final base = await a.execute(OperationRequest.create('x.txt', '0'));
    await b.syncImport([base.operation]);
    final opA = await a.execute(OperationRequest.edit('x.txt', 'A'));
    await b.execute(OperationRequest.create('y.txt', 'B'));
    final r = await b.syncImport([opA.operation]);
    expect(r.conflictBranches.single.origin, BranchOrigin.conflict);
  }, skip: skip);

  test('forged remote operations are rejected (CV-14)', () async {
    final (a, infoA) = await openService('a');
    final (b, _) = await openService('b', workspaceId: infoA.workspaceId);
    final op = (await a.execute(OperationRequest.create('x.txt', '0')))
        .operation;
    final forged = Operation.fromJson({
      ...op.toJson(),
      'version_hash': 'sha256:${'0' * 64}',
    });
    await expectLater(
      b.syncImport([forged]),
      coreError(CoreErrorCode.integrityFailure),
    );
    expect((await b.history()).versions.length, 1);
  }, skip: skip);

  test('calls before open fail with invalid_state', () async {
    final s = FfiCoreService(libraryPath: lib);
    services.add(s);
    await expectLater(s.history(), coreError(CoreErrorCode.invalidState));
  }, skip: skip);
}
