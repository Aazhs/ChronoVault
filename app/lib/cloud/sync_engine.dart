import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;

import '../core/contracts/contracts.dart';
import '../core/core_service.dart';
import '../core/workspace_paths.dart';
import '../security/workspace_key.dart';
import 'encrypted_operations.dart';
import 'cloud_models.dart';
import 'cloud_repository.dart';

/// Persists the pull cursor (`server_seq`) per workspace.
abstract class SyncCursorStore {
  int pullCursor(String workspaceId);
  Future<void> setPullCursor(String workspaceId, int seq);
}

class InMemoryCursorStore implements SyncCursorStore {
  final Map<String, int> _cursors = {};
  @override
  int pullCursor(String workspaceId) => _cursors[workspaceId] ?? 0;
  @override
  Future<void> setPullCursor(String workspaceId, int seq) async =>
      _cursors[workspaceId] = seq;
}

class RejectedOperation {
  const RejectedOperation(this.operationId, this.code, this.message);
  final String operationId;
  final String? code;
  final String? message;
}

/// What one sync round did (CV-10 status UI, CV-16-style counters).
class SyncReport {
  int pushed = 0;
  int duplicates = 0;
  final List<RejectedOperation> rejected = [];
  int pulled = 0;
  int imported = 0;
  int skipped = 0;
  final List<Branch> conflictBranches = [];
  int blobsUploaded = 0;
  int bytesUploaded = 0;
  int blobsDownloaded = 0;
  int bytesDownloaded = 0;
  int filesUpdated = 0;

  /// Separate the acknowledged changes from pull-side batch estimates.
  /// Null means the loaded core does not expose counters.
  DeltaStats? deltaStats;
  DeltaStats? importedStats;

  int get unavailableBlobs =>
      (deltaStats?.unavailableBlobs ?? 0) +
      (importedStats?.unavailableBlobs ?? 0);

  /// Files that differ from the synced history because they have local,
  /// unrecorded edits (left untouched) or their content is not uploaded yet.
  final List<String> needsAttention = [];

  bool get hasChanges =>
      pushed > 0 ||
      imported > 0 ||
      filesUpdated > 0 ||
      conflictBranches.isNotEmpty;
}

String sha256Of(List<int> bytes) => 'sha256:${sha256.convert(bytes)}';

Future<String> _fileHash(Uint8List bytes) => bytes.length < 256 * 1024
    ? Future.value(sha256Of(bytes))
    : Isolate.run(() => sha256Of(bytes));

/// One sync round between the local core and the cloud (CV-10):
///
/// 1. **Push.** Upload the content of every pending operation whose file still
///    has that content (content-addressed blobs), then `push_operations`, then
///    `cv_sync_ack` the ones the server stored. Rejected ones stay queued.
/// 2. **Pull.** `pull_operations_by_seq` from the stored cursor minus a small
///    overlap (concurrent commits can land out of seq order; import is
///    idempotent), then `cv_sync_import`. Divergent chains become conflict
///    branches in the core, never overwrites.
/// 3. **Materialize.** For imported operations that fast-forwarded the current
///    branch, bring the working tree to the new head: files are only written
///    when they had no unrecorded local edits, and every downloaded blob is
///    verified against its SHA-256 before it is written (atomically).
///
/// Encrypted native stores transfer authenticated CVB1 objects directly.
/// Older stores and mock cores use the same format via the app adapter.
class SyncEngine {
  SyncEngine({
    required this.core,
    required this.cloud,
    required this.cipher,
    required this.cursors,
    required this.workspaceRoot,
    this.stateDir,
    this.batchSize = 200,
    this.overlap = 50,
    this.uploadBlobs = true,
  });

  final CoreService core;
  final CloudRepository cloud;
  final WorkspaceCipher cipher;
  late final _operations = EncryptedOperations(cipher);
  final SyncCursorStore cursors;
  final String workspaceRoot;
  final String? stateDir;
  final int batchSize;
  final int overlap;
  final bool uploadBlobs;

  EncryptedWorkspaceCore? get _encryptedCore {
    final service = core;
    return service is EncryptedWorkspaceCore && service.encryptedStore
        ? service
        : null;
  }

  static Set<String> _references(List<Operation> ops) => {
    for (final op in ops) ...[?op.beforeHash, ?op.afterHash],
  };

  Future<void> _transferNative(
    EncryptedWorkspaceCore native,
    String ws,
    List<Operation> ops,
    SyncReport report,
    CancelToken? cancel, {
    Map<String, int>? uploads,
  }) async {
    for (final hash in _references(ops)) {
      cancel?.throwIfCancelled();
      final info = await native.blobInfo(hash);
      if (info.address != cipher.address(hash)) {
        throw const CoreException(CoreErrorCode.cryptoError);
      }
      if (uploads != null) {
        if (!info.present || await cloud.hasBlob(ws, info.address)) continue;
        final encrypted = await native.exportBlob(hash);
        cancel?.throwIfCancelled();
        try {
          if (!await cloud.uploadBlob(ws, info.address, encrypted)) continue;
          uploads[hash] = encrypted.length;
        } on CloudException catch (e) {
          if (e.code == '403') continue;
          rethrow;
        }
        report.blobsUploaded++;
        report.bytesUploaded += encrypted.length;
      } else {
        if (info.present) continue;
        final encrypted = await cloud.downloadBlob(ws, info.address);
        if (encrypted == null) continue;
        cancel?.throwIfCancelled();
        await native.importBlob(hash, encrypted);
        report.blobsDownloaded++;
        report.bytesDownloaded += encrypted.length;
      }
    }
  }

  Future<SyncReport> syncOnce(String workspaceId, {CancelToken? cancel}) async {
    if (cipher.workspaceId != workspaceId) {
      throw const CoreException(CoreErrorCode.cryptoError);
    }
    cancel?.throwIfCancelled();
    final report = SyncReport();
    await _push(workspaceId, report, cancel);
    cancel?.throwIfCancelled();
    await _pull(workspaceId, report, cancel);
    return report;
  }

  // ---- push --------------------------------------------------------------------

  Future<void> _push(String ws, SyncReport report, CancelToken? cancel) async {
    final service = core;
    final deltas = service is DeltaSyncCore ? service : null;
    final batchInfo = deltas != null
        ? await deltas.syncPendingWithStats()
        : SyncPendingBatch(await core.syncPending(), null);
    if (batchInfo.deltaStats != null) report.deltaStats = const DeltaStats();
    final pending = [
      for (final q in batchInfo.operations)
        if (q.state != QueueState.acked && q.operation.workspaceId == ws)
          q.operation,
    ]..sort((a, b) => a.lamport.compareTo(b.lamport));
    if (pending.isEmpty) return;

    // Never append with an unrelated key, even when this device has local
    // changes queued before its first pull.
    final first = await cloud.pullOperations(ws, sinceSeq: 0, limit: 1);
    if (first.operations.isNotEmpty) {
      await _operations.open(first.operations.first);
    }
    cancel?.throwIfCancelled();
    final uploads = <String, int>{};
    if (uploadBlobs) await _uploadBlobs(ws, pending, report, cancel, uploads);

    for (var i = 0; i < pending.length; i += batchSize) {
      cancel?.throwIfCancelled();
      final batch = pending.sublist(
        i,
        (i + batchSize).clamp(0, pending.length),
      );
      final encrypted = [for (final op in batch) await _operations.seal(op)];
      cancel?.throwIfCancelled();
      final results = await cloud.pushOperations(encrypted);
      cancel?.throwIfCancelled();
      final ack = <String>{};
      for (var j = 0; j < batch.length; j++) {
        final r = results[j];
        if (r.status == 'accepted') {
          report.pushed++;
          ack.add(batch[j].id);
        } else if (r.status == 'duplicate') {
          report.duplicates++;
          ack.add(batch[j].id);
        } else {
          report.rejected.add(
            RejectedOperation(batch[j].id, r.errorCode, r.errorMessage),
          );
        }
      }
      if (deltas == null || report.deltaStats == null) {
        await core.syncAck(ack.toList());
      } else if (ack.isNotEmpty) {
        // Match successful writes to acknowledged changes. Consume a receipt
        // once, even when a later batch references the same content.
        final hashes = <String>{};
        var storedBytes = 0;
        for (final op in batch) {
          final hash = op.afterHash;
          if (hash == null ||
              hash == op.beforeHash ||
              !ack.contains(op.id) ||
              op.kind == OperationKind.rename ||
              op.kind == OperationKind.move) {
            continue;
          }
          final bytes = uploads.remove(hash);
          if (bytes != null) {
            hashes.add(hash);
            storedBytes += bytes;
          }
        }
        final stats = await deltas.syncAckWithReceipts(ack.toList(), hashes);
        // A plaintext local store has no knowledge of the app's CVB1 overhead.
        report.deltaStats =
            report.deltaStats! +
            DeltaStats(
              logicalBytesChanged: stats.logicalBytesChanged,
              newChunkBytes: stats.newChunkBytes,
              reusedChunkBytes: stats.reusedChunkBytes,
              uploadedBytes: _encryptedCore == null
                  ? storedBytes
                  : stats.uploadedBytes,
              unavailableBlobs: stats.unavailableBlobs,
            );
      }
      // Later operations depend on earlier ones; stop on the first rejection.
      if (report.rejected.isNotEmpty) break;
    }
  }

  Future<void> _uploadBlobs(
    String ws,
    List<Operation> ops,
    SyncReport report,
    CancelToken? cancel,
    Map<String, int> uploads,
  ) async {
    final native = _encryptedCore;
    if (native != null) {
      await _transferNative(native, ws, ops, report, cancel, uploads: uploads);
      return;
    }
    // Content each operation leaves behind: after_hash, or for rename/move
    // (which carry no after_hash) the moved content.
    final wanted = <String>{
      for (final op in ops)
        if (op.afterHash != null)
          op.afterHash!
        else if (op.newPath != null && op.beforeHash != null)
          op.beforeHash!,
    };
    if (wanted.isEmpty) return;
    // Index the current content of every path the pending operations touch.
    final byHash = <String, Uint8List>{};
    for (final path in {
      for (final op in ops) ...[op.path, if (op.newPath != null) op.newPath!],
    }) {
      cancel?.throwIfCancelled();
      final bytes = await _readOrNull(path);
      if (bytes != null) {
        byHash.putIfAbsent(await _fileHash(bytes), () => bytes);
      }
    }
    for (final hash in wanted) {
      final bytes = byHash[hash];
      if (bytes == null) continue; // superseded by a later local change
      cancel?.throwIfCancelled();
      final address = cipher.address(hash);
      try {
        if (await cloud.hasBlob(ws, address)) continue;
        final encrypted = await cipher.seal(bytes);
        cancel?.throwIfCancelled();
        if (!await cloud.uploadBlob(ws, address, encrypted)) continue;
        uploads[hash] = encrypted.length;
        report.blobsUploaded++;
        report.bytesUploaded += encrypted.length;
      } on CloudException catch (e) {
        // A viewer gets the regular per-operation rejection from the RPC.
        // Other storage failures must leave the operation queued.
        if (e.code != '403') rethrow;
      }
    }
  }

  // ---- pull --------------------------------------------------------------------

  Future<void> _pull(String ws, SyncReport report, CancelToken? cancel) async {
    final start = cursors.pullCursor(ws);
    var since = start > overlap ? start - overlap : 0;
    var cursor = start;
    final pulled = <Operation>[];
    while (true) {
      cancel?.throwIfCancelled();
      final page = await cloud.pullOperations(ws, sinceSeq: since);
      for (final wire in page.operations) {
        cancel?.throwIfCancelled();
        pulled.add(await _operations.open(wire));
      }
      if (page.nextSinceSeq > cursor) cursor = page.nextSinceSeq;
      if (!page.hasMore || page.nextSinceSeq <= since) break;
      since = page.nextSinceSeq;
    }
    report.pulled = pulled.length;
    if (pulled.isEmpty) return;

    // Disk state before import, for the "no unrecorded local edits" check.
    final affected = <String>{
      for (final o in pulled) ...[o.path, if (o.newPath != null) o.newPath!],
    };
    final before = <String, String?>{};
    final localContent = <String, Uint8List>{};
    for (final path in affected) {
      cancel?.throwIfCancelled();
      final bytes = await _readOrNull(path);
      if (bytes == null) {
        before[path] = null;
      } else {
        final h = await _fileHash(bytes);
        before[path] = h;
        localContent[h] = bytes;
      }
    }

    final history0 = await core.history();
    final known = {for (final v in history0.versions) v.id};
    final incoming = pulled.where((o) => !known.contains(o.versionId)).toList();
    // Verify remote content before importing history or advancing the cursor.
    // Otherwise a failed authentication would make the next pull skip the
    // affected versions as already known.
    final native = _encryptedCore;
    if (native != null) {
      await _transferNative(native, ws, incoming, report, cancel);
    } else {
      // Follow the first child of each head in server order, matching native
      // fast-forward selection. A competing branch may touch the same path.
      final children = <String?, Operation>{};
      for (final op in incoming) {
        children.putIfAbsent(op.parentVersionId, () => op);
      }
      final head = history0.versionById(history0.head);
      final line = <Operation>[];
      var next = children.remove(head == null || head.isRoot ? null : head.id);
      while (next != null) {
        line.add(next);
        next = children.remove(next.versionId);
      }
      final (targets, _) = _fileChanges(line);
      for (final hash in targets.values.whereType<String>().toSet()) {
        if (localContent.containsKey(hash)) continue;
        cancel?.throwIfCancelled();
        final address = cipher.address(hash);
        final encrypted = await cloud.downloadBlob(ws, address);
        cancel?.throwIfCancelled();
        if (encrypted == null) continue;
        final bytes = await cipher.open(encrypted);
        if (await _fileHash(bytes) != hash) {
          throw const CoreException(CoreErrorCode.integrityFailure);
        }
        localContent[hash] = bytes;
        report.blobsDownloaded++;
        report.bytesDownloaded += encrypted.length;
      }
    }
    for (var i = 0; i < pulled.length; i += batchSize) {
      cancel?.throwIfCancelled();
      final batch = pulled.sublist(i, (i + batchSize).clamp(0, pulled.length));
      final r = await core.syncImport(batch);
      if (r.deltaStats case final stats?) {
        report.importedStats =
            (report.importedStats ?? const DeltaStats()) + stats;
      }
      report.imported += r.imported;
      report.skipped += r.skipped;
      report.conflictBranches.addAll(r.conflictBranches);
    }
    cancel?.throwIfCancelled();
    if (incoming.isNotEmpty) {
      await _materialize(incoming, before, localContent, report, cancel);
    }
    await cursors.setPullCursor(ws, cursor);
  }

  Future<Uint8List?> _readOrNull(String path) async {
    final f = File(resolveWorkspacePath(workspaceRoot, path));
    return await f.exists() ? f.readAsBytes() : null;
  }

  static (Map<String, String?>, Map<String, String?>) _fileChanges(
    List<Operation> ops,
  ) {
    // Expected final hash per path, and the hash each path had before the
    // first remote operation touched it.
    final expected = <String, String?>{};
    final baseline = <String, String?>{};
    void touch(String path, String? beforeHash) =>
        baseline.putIfAbsent(path, () => beforeHash);
    for (final o in ops) {
      switch (o.kind) {
        case OperationKind.rename || OperationKind.move:
          final target = o.newPath!;
          touch(o.path, o.beforeHash ?? expected[o.path]);
          touch(target, null);
          expected[target] = o.afterHash ?? o.beforeHash ?? expected[o.path];
          expected[o.path] = null;
        case OperationKind.delete:
          touch(o.path, o.beforeHash);
          expected[o.path] = null;
        case OperationKind.create ||
            OperationKind.edit ||
            OperationKind.restore:
          touch(o.path, o.beforeHash);
          expected[o.path] = o.afterHash;
      }
    }

    return (expected, baseline);
  }

  Future<void> _materialize(
    List<Operation> imported,
    Map<String, String?> before,
    Map<String, Uint8List> localContent,
    SyncReport report,
    CancelToken? cancel,
  ) async {
    // Only operations now on the current line (fast-forwards) touch disk.
    final h = await core.history();
    final onLine = <String>{};
    String? cur = h.head;
    while (cur != null && onLine.length < 100000) {
      if (!onLine.add(cur)) break;
      cur = h.versionById(cur)?.firstParentId;
    }
    final ops = imported.where((o) => onLine.contains(o.versionId)).toList()
      ..sort((a, b) => a.lamport.compareTo(b.lamport));
    if (ops.isEmpty) return;

    final (expected, baseline) = _fileChanges(ops);
    for (final entry in expected.entries) {
      cancel?.throwIfCancelled();
      final path = entry.key;
      final want = entry.value;
      final nowBytes = await _readOrNull(path);
      final now = nowBytes == null ? null : await _fileHash(nowBytes);
      if (now == want) continue; // already right (the core may have written it)
      final pre = before[path];
      // An edit may have arrived while authenticating the downloads.
      final clean =
          now == baseline[path] ||
          (pre == baseline[path] &&
              ops.any(
                (op) =>
                    (op.path == path && op.afterHash == now) ||
                    (op.newPath == path &&
                        (op.afterHash ?? op.beforeHash) == now),
              ));
      if (!clean) {
        report.needsAttention.add(path);
        continue;
      }
      final file = File(resolveWorkspacePath(workspaceRoot, path));
      if (want == null) {
        if (await file.exists()) await file.delete();
        report.filesUpdated++;
        continue;
      }
      final bytes = localContent[want];
      if (bytes == null) {
        report.needsAttention.add(path);
        continue;
      }
      await _writeAtomic(file, bytes);
      report.filesUpdated++;
    }
  }

  static Future<void> _writeAtomic(File file, Uint8List bytes) async {
    await file.parent.create(recursive: true);
    final tmp = File(
      p.join(file.parent.path, '.${p.basename(file.path)}.cv-sync.tmp'),
    );
    await tmp.writeAsBytes(bytes, flush: true);
    await tmp.rename(file.path);
  }
}

/// Maps a sync failure to a short user-facing message.
String describeSyncError(Object e) {
  if (e is CloudException) {
    if (e.offline) return "You're offline. Changes will sync when you're back.";
    return e.message;
  }
  if (e is CoreException) return e.userMessage;
  return 'Sync failed. Please try again.';
}
