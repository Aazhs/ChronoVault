import 'dart:convert';
import 'dart:io';

import 'package:chronovault/core/contracts/contracts.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('operations fixture', () {
    final raw = jsonDecode(
      File('test/fixtures/operations.json').readAsStringSync(),
    ) as List;

    test('parses and round-trips exactly', () {
      for (final item in raw) {
        final json = (item as Map).cast<String, dynamic>();
        final op = Operation.fromJson(json);
        expect(op.toJson(), json);
        expect(Operation.fromJson(op.toJson()), op);
      }
    });

    test('maps fields', () {
      final ops = [for (final j in raw) Operation.fromJson((j as Map).cast())];
      expect(ops[0].kind, OperationKind.create);
      expect(ops[0].parentVersionId, isNull);
      expect(ops[0].beforeHash, isNull);
      expect(ops[0].createdAt, DateTime.utc(2026, 12, 21, 10));
      expect(ops[1].kind, OperationKind.rename);
      expect(ops[1].newPath, 'notes/done.md');
      expect(ops[1].parentVersionId, ops[0].versionId);
      expect(ops[1].lamport, 2);
      expect(ops[1].createdAt.millisecond, 250);
    });
  });

  test('OperationRequest helpers match the schema', () {
    final r = OperationRequest.create('a.txt', 'hi');
    expect(r.toJson(), {
      'kind': 'create',
      'path': 'a.txt',
      'content_base64': base64Encode(utf8.encode('hi')),
    });
    expect(r.contentText, 'hi');
    expect(OperationRequest.fromJson(r.toJson()), r);
    expect(OperationRequest.rename('a', 'b').toJson()['new_path'], 'b');
  });

  test('StackState round trip and defaults', () {
    final json = {
      'undo': [
        {
          'id': 'u1',
          'kind': 'edit',
          'path': 'a',
          'created_at': '2026-01-02T03:04:05.678Z',
        },
      ],
      'redo': <dynamic>[],
      'can_undo': true,
      'can_redo': false,
    };
    final s = StackState.fromJson(json);
    expect(s.canUndo, isTrue);
    expect(s.canRedo, isFalse);
    expect(s.toJson(), json);
    expect(StackState.fromJson({'undo': json['undo']}).canUndo, isTrue);
  });

  test('history models round trip', () {
    final json = {
      'head': 'v2',
      'current_branch': 'b1',
      'branches': [
        {
          'id': 'b1',
          'name': 'main',
          'head_version_id': 'v2',
          'base_version_id': null,
          'origin': 'main',
          'created_at': '2026-01-02T03:04:05.678Z',
          'future_field': 1,
        },
      ],
      'versions': [
        {
          'id': 'v2',
          'parent_ids': ['v1'],
          'branch_id': 'b1',
          'operation_id': null,
          'lamport': 2,
          'created_at': '2026-01-02T03:04:05.678Z',
        },
      ],
    };
    final h = HistorySnapshot.fromJson(json);
    expect(h.branches.single.origin, BranchOrigin.main);
    expect(h.versionById('v2')!.firstParentId, 'v1');
    expect(HistorySnapshot.fromJson(h.toJson()), h);
  });

  test('comparison, manifest and queue models round trip', () {
    final cmp = {
      'from_version_id': 'a',
      'to_version_id': 'b',
      'common_ancestor_id': null,
      'files': [
        {
          'path': 'x.txt',
          'status': 'modified',
          'old_hash': 'sha256:${'0' * 64}',
          'new_hash': 'sha256:${'1' * 64}',
          'is_binary': false,
          'hunks': [
            {
              'old_start': 1,
              'old_lines': 1,
              'new_start': 1,
              'new_lines': 1,
              'lines': ['-a', '+b'],
            },
          ],
        },
        {'path': 'bin', 'status': 'added', 'is_binary': true},
      ],
    };
    final vc = VersionComparison.fromJson(cmp);
    expect(vc.files.first.hunks!.single.lines, ['-a', '+b']);
    expect(vc.files.last.hunks, isNull);
    expect(vc.changedFiles.length, 2);
    expect(VersionComparison.fromJson(vc.toJson()), vc);

    final manifest = {
      'id': 'm',
      'workspace_id': 'w',
      'version_id': null,
      'created_at': '2026-01-02T03:04:05.678Z',
      'entries': [
        {
          'path': 'x',
          'size': 3,
          'hash': 'sha256:${'a' * 64}',
          'chunks': [
            {'hash': 'sha256:${'a' * 64}', 'offset': 0, 'size': 3},
          ],
        },
      ],
      'total_size': 3,
      'manifest_hash': 'sha256:${'b' * 64}',
    };
    final sm = SnapshotManifest.fromJson(manifest);
    expect(sm.entries.single.chunks.single.size, 3);
    expect(SnapshotManifest.fromJson(sm.toJson()), sm);

    final fixture = (jsonDecode(
      File('test/fixtures/operations.json').readAsStringSync(),
    ) as List).first;
    final queued = {
      'operation': fixture,
      'attempts': 2,
      'state': 'in_flight',
      'last_error': 'offline',
    };
    final q = QueuedOperation.fromJson(queued);
    expect(q.state, QueueState.inFlight);
    expect(q.toJson(), queued);

    final imp = ImportResult.fromJson({
      'imported': 1,
      'skipped': 2,
      'conflict_branches': <dynamic>[],
    });
    expect(imp.skipped, 2);
  });

  test('ProgressEvent fraction', () {
    expect(
      const ProgressEvent(phase: 'scan', done: 1, total: 4).fraction,
      0.25,
    );
    expect(
      const ProgressEvent(phase: 'scan', done: 1, total: 0).fraction,
      isNull,
    );
  });

  group('errors', () {
    test('numeric and string names match error_codes.md', () {
      const expected = {
        0: 'ok',
        1: 'invalid_argument',
        2: 'not_found',
        3: 'already_exists',
        4: 'io_error',
        5: 'path_outside_workspace',
        6: 'integrity_failure',
        7: 'stack_underflow',
        8: 'invalid_state',
        9: 'cycle_detected',
        10: 'conflict',
        11: 'cancelled',
        12: 'serialization_error',
        13: 'unsupported',
        14: 'transport_error',
        15: 'crypto_error',
        99: 'internal',
      };
      expect(CoreErrorCode.values.length, expected.length);
      expected.forEach((code, name) {
        expect(CoreErrorCode.fromCode(code).wireName, name);
        expect(CoreErrorCode.fromWire(name).code, code);
      });
      expect(CoreErrorCode.fromCode(1234), CoreErrorCode.internal);
      expect(CoreErrorCode.fromWire('nope'), CoreErrorCode.internal);
    });

    test('CoreException from error JSON', () {
      final e = CoreException.fromJson({
        'error': {'code': 'stack_underflow', 'message': 'empty'},
      });
      expect(e.code, CoreErrorCode.stackUnderflow);
      expect(e.message, 'empty');
      expect(e.userMessage, isNotEmpty);
      expect(CoreException.fromStatus(11).isCancelled, isTrue);
      expect(CoreErrorCode.transportError.retryable, isTrue);
    });
  });
}
