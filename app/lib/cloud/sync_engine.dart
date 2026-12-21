import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;

import '../core/contracts/contracts.dart';
import '../core/core_service.dart';
import '../core/workspace_paths.dart';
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
/// Interim until the native blob ABI lands (see docs/core/workspace.md: "No
/// blob transfer in the ABI yet"): blobs are read from / written to the
/// working tree here. Blobs are plaintext in a private, RLS-protected bucket
/// until CV-15 adds client-side encryption.
class SyncEngine {
  SyncEngine({
    required this.core,
    required this.cloud,
    required this.cursors,
    required this.workspaceRoot,
    this.stateDir,
    this.batchSize = 200,
    this.overlap = 50,
    this.uploadBlobs = true,
  });

  final CoreService core;
  final CloudRepository cloud;
  final SyncCursorStore cursors;
  final String workspaceRoot;
  final String? stateDir;
  final int batchSize;
  final int overlap;
  final bool uploadBlobs;

  Future<SyncReport> syncOnce(String workspaceId, {CancelToken? cancel}) async {
    final report = SyncReport();
    await _push(workspaceId, report, cancel);
    cancel?.throwIfCancelled();
    await _pull(workspaceId, report, cancel);
    return report;
  }

  // ---- push --------------------------------------------------------------------

  Future<void> _push(String ws, SyncReport report, CancelToken? cancel) async {
    final pending = [
      for (final q in await core.syncPending())
        if (q.state != QueueState.acked && q.operation.workspaceId == ws)
          q.operation,
    ]..sort((a, b) => a.lamport.compareTo(b.lamport));
    if (pending.isEmpty) return;

    if (uploadBlobs) await _uploadBlobs(ws, pending, report);

    for (var i = 0; i < pending.length; i += batchSize) {
      cancel?.throwIfCancelled();
      final batch = pending.sublist(
        i,
        (i + batchSize).clamp(0, pending.length),
      );
      final results = await cloud.pushOperations(batch);
      final ack = <String>[];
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
      await core.syncAck(ack);
      // Later operations depend on earlier ones; stop on the first rejection.
      if (report.rejected.isNotEmpty) break;
    }
  }

  Future<void> _uploadBlobs(
    String ws,
    List<Operation> ops,
    SyncReport report,
  ) async {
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
      final bytes = await _readOrNull(path);
      if (bytes != null) byHash.putIfAbsent(sha256Of(bytes), () => bytes);
    }
    for (final hash in wanted) {
      final bytes = byHash[hash];
      if (bytes == null) continue; // superseded by a later local change
      try {
        if (await cloud.hasBlob(ws, hash)) continue;
        await cloud.uploadBlob(ws, hash, bytes);
      } on CloudException catch (e) {
        if (e.offline) rethrow;
        // Not allowed (viewer) or transient storage error: the push below
        // reports the real reason; receivers retry the download later.
        continue;
      }
      report.blobsUploaded++;
      report.bytesUploaded += bytes.length;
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
      pulled.addAll(page.operations);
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
      final bytes = await _readOrNull(path);
      if (bytes == null) {
        before[path] = null;
      } else {
        final h = sha256Of(bytes);
        before[path] = h;
        localContent[h] = bytes;
      }
    }

    final importedIds = <String>{};
    final history0 = await core.history();
    final known = {for (final v in history0.versions) v.id};
    for (var i = 0; i < pulled.length; i += batchSize) {
      final batch = pulled.sublist(i, (i + batchSize).clamp(0, pulled.length));
      final r = await core.syncImport(batch);
      report.imported += r.imported;
      report.skipped += r.skipped;
      report.conflictBranches.addAll(r.conflictBranches);
    }
    await cursors.setPullCursor(ws, cursor);
    for (final o in pulled) {
      if (!known.contains(o.versionId)) importedIds.add(o.id);
    }
    if (importedIds.isEmpty) return;
    await _materialize(
      ws,
      [
        for (final o in pulled)
          if (importedIds.contains(o.id)) o,
      ],
      before,
      localContent,
      report,
    );
  }

  Future<Uint8List?> _readOrNull(String path) async {
    final f = File(resolveWorkspacePath(workspaceRoot, path));
    return await f.exists() ? f.readAsBytes() : null;
  }

  Future<void> _materialize(
    String ws,
    List<Operation> imported,
    Map<String, String?> before,
    Map<String, Uint8List> localContent,
    SyncReport report,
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

    for (final entry in expected.entries) {
      final path = entry.key;
      final want = entry.value;
      final nowBytes = await _readOrNull(path);
      final now = nowBytes == null ? null : sha256Of(nowBytes);
      if (now == want) continue; // already right (the core may have written it)
      final pre = before[path];
      final clean = pre == baseline[path] || now == baseline[path];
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
      var bytes = localContent[want];
      if (bytes == null) {
        bytes = await cloud.downloadBlob(ws, want);
        if (bytes == null) {
          report.needsAttention.add(path);
          continue;
        }
        if (sha256Of(bytes) != want) {
          throw CoreException(
            CoreErrorCode.integrityFailure,
            'Downloaded content for $path does not match its hash',
          );
        }
        report.blobsDownloaded++;
        report.bytesDownloaded += bytes.length;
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
