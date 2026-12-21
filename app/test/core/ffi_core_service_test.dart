// Integration tests for the FFI adapter against the real native core.
@TestOn('vm')
library;

import 'dart:convert';
import 'dart:io';

import 'package:chronovault/core/contracts/contracts.dart';
import 'package:chronovault/core/core_service.dart';
import 'package:chronovault/core/ffi/ffi_core_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:uuid/uuid.dart';

void main() {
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
    final s = FfiCoreService();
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
  });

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
  });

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
  });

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
  });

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
  });

  test('snapshot with progress and cancellation', () async {
    final (s, _) = await openService('a');
    for (var i = 0; i < 5; i++) {
      await s.execute(OperationRequest.create('f$i.txt', 'content $i\n'));
    }
    final events = <ProgressEvent>[];
    final manifest = await s.snapshot(onProgress: events.add);
    expect(manifest.entries.length, 5);
    expect(manifest.manifestHash, startsWith('sha256:'));
    expect(manifest.deltaStats!.logicalBytesChanged, manifest.totalSize);
    final second = await s.snapshot();
    expect(second.deltaStats!.logicalBytesChanged, 0);
    expect(second.deltaStats!.reusedChunkBytes, manifest.totalSize);
    expect(second.deltaStats!.uploadedBytes, 0);
    expect(SnapshotManifest.fromJson(second.toJson()), second);

    final cancel = CancelToken()..cancel();
    await expectLater(
      s.snapshot(cancel: cancel),
      coreError(CoreErrorCode.cancelled),
    );
  });

  test('two devices: pending, ack and import into a shared root', () async {
    final (a, infoA) = await openService('a');
    final (b, infoB) = await openService('b', workspaceId: infoA.workspaceId);
    expect(infoB.rootVersionId, infoA.rootVersionId);

    await a.execute(OperationRequest.create('shared.txt', 'hi\n'));
    final pending = await a.syncPending();
    expect(pending.single.operation.path, 'shared.txt');
    final estimate = await a.syncPendingWithStats();
    expect(estimate.deltaStats!.logicalBytesChanged, 3);
    expect(estimate.deltaStats!.uploadedBytes, 0);

    final result = await b.syncImport([for (final q in pending) q.operation]);
    expect(result.imported, 1);
    expect(result.deltaStats!.unavailableBlobs, 1);
    expect(result.deltaStats!.logicalBytesChanged, 0);
    final hb = await b.history();
    expect(hb.versions.length, 2);

    await a.syncAck([pending.single.operation.id]);
    expect(await a.syncPending(), isEmpty);
    expect((await a.workspaceInfo()).pendingCount, 0);

    // Re-import is idempotent.
    final again = await b.syncImport([pending.single.operation]);
    expect(again.imported, 0);
  });

  test(
    'receipts count a hash once and repeated acknowledgements cost zero',
    () async {
      final (s, _) = await openService('receipts');
      final a = await s.execute(OperationRequest.create('a', 'abc'));
      final b = await s.execute(OperationRequest.create('b', 'abc'));
      final ids = [a.operation.id, b.operation.id];
      final hashes = {a.operation.afterHash!};
      expect(
        await s.syncAckWithReceipts(ids, hashes),
        const DeltaStats(
          logicalBytesChanged: 6,
          newChunkBytes: 3,
          reusedChunkBytes: 3,
          uploadedBytes: 3,
        ),
      );
      expect(await s.syncAckWithReceipts(ids, hashes), const DeltaStats());
    },
  );

  test(
    'capture records external saves, ignores scratch files and resumes safely',
    () async {
      final (s, info) = await openService('watch');
      final changes = <String>[];
      final sub = s.events
          .where((e) => e is CoreStateChanged)
          .listen((e) => changes.add((e as CoreStateChanged).reason));
      addTearDown(sub.cancel);
      expect(s.supportsCapture, isTrue);
      expect((await s.captureStatus()).running, isFalse);
      const options = CaptureOptions(
        pollIntervalMs: 20,
        debounceMs: 40,
        rescanIntervalMs: 200,
        maxFileBytes: 128,
      );
      await s.captureStart(options);
      expect((await s.capturePause()).paused, isTrue);
      void save(String name, String text) {
        final file = File(p.join(info.workspaceRoot, name));
        file.parent.createSync(recursive: true);
        file.writeAsStringSync(text);
      }

      for (final name in [
        '.chronovault/state',
        'editor.swp',
        'save.TMP',
        'backup~',
        '.cvtmp-sync',
        'x.part',
      ]) {
        save(name, 'ignored');
      }
      save('too-large', 'x' * 129);
      save('tracked.txt', 'first');
      save('tracked.txt', 'final');
      expect(await s.syncPending(), isEmpty);
      expect((await s.captureResume()).paused, isFalse);
      Future<void> waitFor(int count) async {
        final deadline = DateTime.now().add(const Duration(seconds: 5));
        while (DateTime.now().isBefore(deadline)) {
          if ((await s.captureStatus()).captured >= count) return;
          await Future<void>.delayed(const Duration(milliseconds: 25));
        }
        fail('Timed out waiting for $count captured operations');
      }

      await waitFor(1);
      expect((await s.syncPending()).single.operation.path, 'tracked.txt');
      expect(changes, contains('capture'));
      expect(await text(s, 'tracked.txt'), 'final');
      await s.capturePause();
      save('tracked.txt', 'second');
      await s.captureResume();
      await waitFor(2);
      final stopped = await s.captureStop();
      expect(stopped.running, isFalse);
      expect(stopped.captured, 2);
      await s.undo();
      expect(await text(s, 'tracked.txt'), 'final');
      await s.captureStart(options);
      await s.close();
      await s.open(
        workspaceRoot: info.workspaceRoot,
        stateDir: info.stateDir,
        deviceId: info.deviceId,
      );
      expect((await s.captureStatus()).running, isFalse);
    },
  );

  test('divergent edits become a conflict branch', () async {
    final (a, infoA) = await openService('a');
    final (b, _) = await openService('b', workspaceId: infoA.workspaceId);
    final base = await a.execute(OperationRequest.create('x.txt', '0'));
    await b.syncImport([base.operation]);
    final opA = await a.execute(OperationRequest.edit('x.txt', 'A'));
    await b.execute(OperationRequest.create('y.txt', 'B'));
    final r = await b.syncImport([opA.operation]);
    expect(r.conflictBranches.single.origin, BranchOrigin.conflict);
  });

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
  });

  test('calls before open fail with invalid_state', () async {
    final s = FfiCoreService();
    services.add(s);
    await expectLater(s.history(), coreError(CoreErrorCode.invalidState));
  });
}
