import 'package:chronovault/core/contracts/contracts.dart';
import 'package:chronovault/core/core_service.dart';
import 'package:chronovault/core/mock/line_diff.dart';
import 'package:chronovault/core/mock/mock_core_service.dart';
import 'package:flutter_test/flutter_test.dart';

const _device = 'a1b2c3d4-e5f6-4a7b-8c9d-0e1f2a3b4c5d';

Future<MockCoreService> _open({bool seed = false}) async {
  final s = MockCoreService(seedDemo: seed, stepDelay: Duration.zero);
  await s.open(workspaceRoot: '/ws', stateDir: '/state', deviceId: _device);
  return s;
}

Future<String> _text(CoreService s, String path) async =>
    String.fromCharCodes(await s.readFile(path));

Matcher _coreError(CoreErrorCode code) =>
    throwsA(isA<CoreException>().having((e) => e.code, 'code', code));

void main() {
  group('lifecycle', () {
    test('requires open', () async {
      final s = MockCoreService(stepDelay: Duration.zero);
      await expectLater(s.history(), _coreError(CoreErrorCode.invalidState));
      await s.open(workspaceRoot: '/w', stateDir: '/s', deviceId: _device);
      expect(s.isOpen, isTrue);
      await s.close();
      expect(s.isOpen, isFalse);
    });

    test('seeded demo workspace is rich', () async {
      final s = await _open(seed: true);
      final h = await s.history();
      expect(
        h.branches.map((b) => b.name),
        containsAll(['main', 'experiment']),
      );
      expect(h.versions.length, greaterThanOrEqualTo(6));
      expect(h.branchById(h.currentBranch)!.name, 'main');
      final stacks = await s.stackState();
      expect(stacks.canUndo, isTrue);
      expect(stacks.canRedo, isTrue);
      expect((await s.listFiles()).map((f) => f.path), contains('README.md'));
    });
  });

  group('execute / undo / redo', () {
    test('create, edit, rename, delete update the tree and stacks', () async {
      final s = await _open();
      final r1 = await s.execute(OperationRequest.create('a.txt', 'one\n'));
      expect(r1.operation.parentVersionId, isNull);
      expect(r1.operation.afterHash, startsWith('sha256:'));
      expect(r1.operation.idempotencyKey, '$_device:1');
      final r2 = await s.execute(OperationRequest.edit('a.txt', 'two\n'));
      expect(r2.operation.parentVersionId, r1.operation.versionId);
      expect(r2.operation.beforeHash, r1.operation.afterHash);
      expect(r2.operation.lamport, 2);
      await s.execute(OperationRequest.rename('a.txt', 'dir/b.txt'));
      expect(await _text(s, 'dir/b.txt'), 'two\n');
      final r4 = await s.execute(OperationRequest.delete('dir/b.txt'));
      expect(r4.operation.afterHash, isNull);
      expect(await s.listFiles(), isEmpty);
      expect(r4.stacks.undo.length, 4);
      expect(r4.stacks.undo.first.kind, OperationKind.delete);
    });

    test('undo/redo record inverse operations', () async {
      final s = await _open();
      final c = await s.execute(OperationRequest.create('a.txt', 'x'));
      final u = await s.undo();
      expect(u.operation.kind, OperationKind.delete);
      expect(u.operation.revertsOperationId, c.operation.id);
      expect(await s.listFiles(), isEmpty);
      expect(u.stacks.canUndo, isFalse);
      expect(u.stacks.canRedo, isTrue);
      final r = await s.redo();
      expect(r.operation.kind, OperationKind.create);
      expect(r.operation.revertsOperationId, c.operation.id);
      expect(await _text(s, 'a.txt'), 'x');
      expect(r.stacks.canRedo, isFalse);
      // History preserved: 3 versions, never destroyed.
      expect((await s.history()).versions.length, 3);
    });

    test('undo of edit and rename restores previous state', () async {
      final s = await _open();
      await s.execute(OperationRequest.create('a.txt', 'v1'));
      await s.execute(OperationRequest.edit('a.txt', 'v2'));
      await s.undo();
      expect(await _text(s, 'a.txt'), 'v1');
      await s.execute(OperationRequest.rename('a.txt', 'b.txt'));
      final u = await s.undo();
      expect(u.operation.kind, OperationKind.rename);
      expect(u.operation.path, 'b.txt');
      expect(await _text(s, 'a.txt'), 'v1');
    });

    test('new operation clears redo stack', () async {
      final s = await _open();
      await s.execute(OperationRequest.create('a.txt', 'x'));
      await s.undo();
      final r = await s.execute(OperationRequest.create('b.txt', 'y'));
      expect(r.stacks.canRedo, isFalse);
    });

    test('stack_underflow on empty stacks', () async {
      final s = await _open();
      await expectLater(s.undo(), _coreError(CoreErrorCode.stackUnderflow));
      await expectLater(s.redo(), _coreError(CoreErrorCode.stackUnderflow));
    });

    test('validation errors', () async {
      final s = await _open();
      await s.execute(OperationRequest.create('a.txt', 'x'));
      await expectLater(
        s.execute(OperationRequest.create('a.txt', 'x')),
        _coreError(CoreErrorCode.alreadyExists),
      );
      await expectLater(
        s.execute(OperationRequest.edit('nope.txt', 'x')),
        _coreError(CoreErrorCode.notFound),
      );
      await expectLater(
        s.execute(OperationRequest.create('../evil', 'x')),
        _coreError(CoreErrorCode.pathOutsideWorkspace),
      );
      await expectLater(
        s.execute(OperationRequest.create('/abs', 'x')),
        _coreError(CoreErrorCode.pathOutsideWorkspace),
      );
      await expectLater(
        s.execute(
          const OperationRequest(kind: OperationKind.create, path: 'z'),
        ),
        _coreError(CoreErrorCode.invalidArgument),
      );
      await expectLater(
        s.execute(
          const OperationRequest(kind: OperationKind.rename, path: 'a.txt'),
        ),
        _coreError(CoreErrorCode.invalidArgument),
      );
    });

    test('failed operations leave state untouched', () async {
      final s = await _open();
      await s.execute(OperationRequest.create('a.txt', 'x'));
      try {
        await s.execute(OperationRequest.create('a.txt', 'y'));
      } on CoreException {
        // expected
      }
      expect((await s.history()).versions.length, 1);
      expect((await s.stackState()).undo.length, 1);
    });
  });

  group('versions and branches', () {
    test('first commit creates main; versions chain', () async {
      final s = await _open();
      final a = await s.execute(OperationRequest.create('a', '1'));
      final b = await s.execute(OperationRequest.edit('a', '2'));
      final h = await s.history();
      expect(h.branches.single.name, 'main');
      expect(h.branches.single.origin, BranchOrigin.main);
      expect(h.head, b.operation.versionId);
      expect(h.versionById(h.head)!.parentIds, [a.operation.versionId]);
      expect(h.versionById(a.operation.versionId)!.isRoot, isTrue);
    });

    test('checkout then commit auto-branches', () async {
      final s = await _open();
      final a = await s.execute(OperationRequest.create('a', '1'));
      await s.execute(OperationRequest.edit('a', '2'));
      final head = await s.checkout(a.operation.versionId);
      expect(head, a.operation.versionId);
      expect(await _text(s, 'a'), '1');
      await s.execute(OperationRequest.edit('a', '3'));
      final h = await s.history();
      expect(h.branches.length, 2);
      final auto = h.branchById(h.currentBranch)!;
      expect(auto.name, 'branch-1');
      expect(auto.baseVersionId, a.operation.versionId);
      expect(
        h.branches.firstWhere((b) => b.name == 'main').headVersionId,
        isNot(h.head),
      );
      // Main's history was preserved.
      expect(h.versions.length, 3);
    });

    test('createBranch', () async {
      final s = await _open();
      final a = await s.execute(OperationRequest.create('a', '1'));
      await s.execute(OperationRequest.edit('a', '2'));
      final br = await s.createBranch(
        'feature',
        fromVersionId: a.operation.versionId,
      );
      expect(br.origin, BranchOrigin.user);
      expect(br.headVersionId, a.operation.versionId);
      await expectLater(
        s.createBranch('feature'),
        _coreError(CoreErrorCode.alreadyExists),
      );
      await expectLater(
        s.createBranch(' '),
        _coreError(CoreErrorCode.invalidArgument),
      );
      await expectLater(
        s.createBranch('x', fromVersionId: 'missing'),
        _coreError(CoreErrorCode.notFound),
      );
      // Like the native core, creating a branch does not switch to it.
      expect(
        (await s.history()).branchById((await s.history()).currentBranch)!.name,
        'main',
      );
      await s.checkout(br.headVersionId);
      await s.execute(OperationRequest.edit('a', 'f'));
      final h = await s.history();
      expect(h.branches.length, 2);
      expect(h.branchById(h.currentBranch)!.name, 'feature');
    });

    test('restore records a new operation and is undoable', () async {
      final s = await _open();
      final a = await s.execute(OperationRequest.create('a', '1'));
      await s.execute(OperationRequest.edit('a', '2'));
      final op = await s.restore(a.operation.versionId, path: 'a');
      expect(op.kind, OperationKind.restore);
      expect(op.restoreFromVersionId, a.operation.versionId);
      expect(await _text(s, 'a'), '1');
      expect((await s.history()).versions.length, 3);
      await s.undo();
      expect(await _text(s, 'a'), '2');
      await expectLater(
        s.restore('missing'),
        _coreError(CoreErrorCode.notFound),
      );
    });

    test('whole-workspace restore', () async {
      final s = await _open();
      final a = await s.execute(OperationRequest.create('a', '1'));
      await s.execute(OperationRequest.create('b', '2'));
      final last = await s.restore(a.operation.versionId);
      expect((await s.listFiles()).map((f) => f.path), ['a']);
      // One operation per changed file, like the native core.
      expect(last.kind, OperationKind.delete);
      expect(last.path, 'b');
    });
  });

  group('compare', () {
    test('modified, added, removed, renamed, unchanged', () async {
      final s = await _open();
      final v1 = await s.execute(OperationRequest.create('keep.txt', 'k\n'));
      await s.execute(OperationRequest.create('mod.txt', 'a\nb\nc\n'));
      final base = await s.execute(OperationRequest.create('gone.txt', 'g\n'));
      await s.execute(OperationRequest.edit('mod.txt', 'a\nB\nc\n'));
      await s.execute(OperationRequest.delete('gone.txt'));
      await s.execute(OperationRequest.create('new.txt', 'n\n'));
      final last = await s.execute(
        OperationRequest.rename('keep.txt', 'kept.txt'),
      );
      final cmp = await s.compare(
        base.operation.versionId,
        last.operation.versionId,
      );
      final byPath = {for (final f in cmp.files) f.path: f};
      expect(byPath['mod.txt']!.status, FileStatus.modified);
      expect(byPath['mod.txt']!.hunks!.single.lines, [' a', '-b', '+B', ' c']);
      expect(byPath['gone.txt']!.status, FileStatus.removed);
      expect(byPath['new.txt']!.status, FileStatus.added);
      expect(byPath['kept.txt']!.status, FileStatus.renamed);
      expect(byPath['kept.txt']!.oldPath, 'keep.txt');
      expect(cmp.commonAncestorId, base.operation.versionId);
      expect(v1.operation.versionId, isNotEmpty);
      final same = await s.compare(
        base.operation.versionId,
        base.operation.versionId,
      );
      expect(same.changedFiles, isEmpty);
      await expectLater(
        s.compare('x', 'y'),
        _coreError(CoreErrorCode.notFound),
      );
    });

    test('common ancestor across branches', () async {
      final s = await _open(seed: true);
      final h = await s.history();
      final main = h.branches.firstWhere((b) => b.name == 'main');
      final exp = h.branches.firstWhere((b) => b.name == 'experiment');
      final cmp = await s.compare(main.headVersionId, exp.headVersionId);
      expect(cmp.commonAncestorId, exp.baseVersionId);
      expect(cmp.changedFiles, isNotEmpty);
    });
  });

  group('line diff', () {
    test('identical input has no hunks', () {
      expect(diffLines(['a'], ['a']), isEmpty);
    });

    test('hunk numbering and context', () {
      final old = [for (var i = 1; i <= 20; i++) 'l$i'];
      final neu = [...old]..[9] = 'CHANGED';
      final h = diffLines(old, neu);
      expect(h.length, 1);
      expect(h.single.oldStart, 7);
      expect(h.single.oldLines, 7);
      expect(h.single.newLines, 7);
      expect(h.single.lines, contains('-l10'));
      expect(h.single.lines, contains('+CHANGED'));
    });

    test('distant changes produce separate hunks', () {
      final old = [for (var i = 1; i <= 30; i++) 'l$i'];
      final neu = [...old]
        ..[1] = 'x'
        ..[28] = 'y';
      expect(diffLines(old, neu).length, 2);
    });
  });

  group('long operations', () {
    test('checkout reports progress', () async {
      final s = await _open(seed: true);
      final h = await s.history();
      final events = <ProgressEvent>[];
      await s.checkout(h.versions.first.id, onProgress: events.add);
      expect(events.first.done, 0);
      expect(events.last.done, events.last.total);
    });

    test('checkout can be cancelled and leaves state unchanged', () async {
      final s = await _open(seed: true);
      final before = await s.history();
      final token = CancelToken();
      final future = s.checkout(
        before.versions.first.id,
        cancel: token,
        onProgress: (e) {
          if (e.done == 1) token.cancel();
        },
      );
      await expectLater(future, _coreError(CoreErrorCode.cancelled));
      expect((await s.history()).head, before.head);
    });

    test('snapshot produces a manifest and honours cancel', () async {
      final s = await _open(seed: true);
      final m = await s.snapshot();
      expect(
        m.entries.map((e) => e.path).toList(),
        (m.entries.map((e) => e.path).toList()..sort()),
      );
      expect(m.totalSize, m.entries.fold<int>(0, (a, e) => a + e.size));
      expect(m.manifestHash, startsWith('sha256:'));
      final token = CancelToken()..cancel();
      await expectLater(
        s.snapshot(cancel: token),
        _coreError(CoreErrorCode.cancelled),
      );
    });

    test('CancelToken', () async {
      final t = CancelToken();
      expect(t.isCancelled, isFalse);
      t.cancel();
      t.cancel();
      expect(t.isCancelled, isTrue);
      await t.whenCancelled;
      expect(t.throwIfCancelled, throwsA(isA<CoreException>()));
    });
  });

  group('sync', () {
    test('queue holds operations until acked', () async {
      final s = await _open();
      final a = await s.execute(OperationRequest.create('a', '1'));
      await s.execute(OperationRequest.edit('a', '2'));
      var pending = await s.syncPending();
      expect(pending.length, 2);
      expect(pending.first.state, QueueState.pending);
      await s.syncAck([a.operation.id]);
      pending = await s.syncPending();
      expect(pending.length, 1);
    });

    test(
      'import is idempotent and divergent ops become conflict branches',
      () async {
        final s = await _open();
        final a = await s.execute(OperationRequest.create('a', '1'));
        final remote = Operation(
          id: '11111111-1111-4111-8111-111111111111',
          workspaceId: a.operation.workspaceId,
          deviceId: '22222222-2222-4222-8222-222222222222',
          kind: OperationKind.edit,
          path: 'a',
          parentVersionId: a.operation.versionId,
          versionId: '33333333-3333-4333-8333-333333333333',
          lamport: 5,
          createdAt: DateTime.utc(2026, 12, 21),
          idempotencyKey: '22222222-2222-4222-8222-222222222222:5',
        );
        final r1 = await s.syncImport([remote]);
        expect(r1.imported, 1);
        expect(r1.conflictBranches.single.origin, BranchOrigin.conflict);
        final r2 = await s.syncImport([remote]);
        expect(r2.imported, 0);
        expect(r2.skipped, 1);
        final h = await s.history();
        expect(h.branches.length, 2);
        expect(h.versionById(remote.versionId), isNotNull);
      },
    );
  });

  test('emits state changes', () async {
    final s = await _open();
    final events = <CoreEvent>[];
    final sub = s.events.listen(events.add);
    await s.execute(OperationRequest.create('a', '1'));
    await s.undo();
    await Future<void>.delayed(Duration.zero);
    await sub.cancel();
    final changes = events.whereType<CoreStateChanged>().toList();
    expect(changes.map((e) => e.reason), ['execute', 'undo']);
    expect(changes[1].revision, greaterThan(changes[0].revision));
  });
}
