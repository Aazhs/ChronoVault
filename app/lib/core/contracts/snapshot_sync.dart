import 'history.dart';
import 'json_util.dart';
import 'operation.dart';

/// Per-call counters. A pending queue estimate must never be accumulated.
class DeltaStats with JsonEquatable {
  const DeltaStats({
    this.logicalBytesChanged = 0,
    this.newChunkBytes = 0,
    this.reusedChunkBytes = 0,
    this.uploadedBytes = 0,
    this.unavailableBlobs = 0,
  });

  final int logicalBytesChanged;
  final int newChunkBytes;
  final int reusedChunkBytes;
  final int uploadedBytes;
  final int unavailableBlobs;

  factory DeltaStats.fromJson(Json json) => DeltaStats(
    logicalBytesChanged: requireField<int>(json, 'logical_bytes_changed'),
    newChunkBytes: requireField<int>(json, 'new_chunk_bytes'),
    reusedChunkBytes: requireField<int>(json, 'reused_chunk_bytes'),
    uploadedBytes: requireField<int>(json, 'uploaded_bytes'),
    unavailableBlobs: optionalField<int>(json, 'unavailable_blobs') ?? 0,
  );

  static DeltaStats? fromResult(Json json) {
    final stats = optionalField<Json>(json, 'delta_stats');
    return stats == null ? null : DeltaStats.fromJson(stats);
  }

  DeltaStats operator +(DeltaStats other) => DeltaStats(
    logicalBytesChanged: logicalBytesChanged + other.logicalBytesChanged,
    newChunkBytes: newChunkBytes + other.newChunkBytes,
    reusedChunkBytes: reusedChunkBytes + other.reusedChunkBytes,
    uploadedBytes: uploadedBytes + other.uploadedBytes,
    unavailableBlobs: unavailableBlobs + other.unavailableBlobs,
  );

  @override
  Json toJson() => {
    'logical_bytes_changed': logicalBytesChanged,
    'new_chunk_bytes': newChunkBytes,
    'reused_chunk_bytes': reusedChunkBytes,
    'uploaded_bytes': uploadedBytes,
    'unavailable_blobs': unavailableBlobs,
  };
}

class SyncPendingBatch {
  const SyncPendingBatch(this.operations, this.deltaStats);
  final List<QueuedOperation> operations;
  final DeltaStats? deltaStats;
}

class ManifestChunk with JsonEquatable {
  const ManifestChunk({
    required this.hash,
    required this.offset,
    required this.size,
  });

  factory ManifestChunk.fromJson(Json json) => ManifestChunk(
    hash: requireField<String>(json, 'hash'),
    offset: requireField<int>(json, 'offset'),
    size: requireField<int>(json, 'size'),
  );

  final String hash;
  final int offset;
  final int size;

  @override
  Json toJson() => {'hash': hash, 'offset': offset, 'size': size};
}

/// `#/$defs/ManifestEntry`.
class ManifestEntry with JsonEquatable {
  const ManifestEntry({
    required this.path,
    required this.size,
    required this.hash,
    required this.chunks,
  });

  factory ManifestEntry.fromJson(Json json) => ManifestEntry(
    path: requireField<String>(json, 'path'),
    size: requireField<int>(json, 'size'),
    hash: requireField<String>(json, 'hash'),
    chunks: parseList(json['chunks'], ManifestChunk.fromJson, 'chunks'),
  );

  final String path;
  final int size;
  final String hash;
  final List<ManifestChunk> chunks;

  @override
  Json toJson() => {
    'path': path,
    'size': size,
    'hash': hash,
    'chunks': chunks.map((c) => c.toJson()).toList(),
  };
}

/// `#/$defs/SnapshotManifest`.
class SnapshotManifest with JsonEquatable {
  const SnapshotManifest({
    required this.id,
    required this.workspaceId,
    required this.createdAt,
    required this.entries,
    required this.totalSize,
    required this.manifestHash,
    this.deltaStats,
    this.versionId,
  });

  factory SnapshotManifest.fromJson(Json json) => SnapshotManifest(
    id: requireField<String>(json, 'id'),
    workspaceId: requireField<String>(json, 'workspace_id'),
    versionId: optionalField<String>(json, 'version_id'),
    createdAt: parseTimestamp(json['created_at'], 'created_at'),
    entries: parseList(json['entries'], ManifestEntry.fromJson, 'entries'),
    totalSize: requireField<int>(json, 'total_size'),
    deltaStats: DeltaStats.fromResult(json),
    manifestHash: requireField<String>(json, 'manifest_hash'),
  );

  final String id;
  final String workspaceId;
  final String? versionId;
  final DateTime createdAt;

  /// Sorted by path.
  final List<ManifestEntry> entries;
  final int totalSize;
  final String manifestHash;
  final DeltaStats? deltaStats;

  @override
  Json toJson() => compact({
    'id': id,
    'workspace_id': workspaceId,
    'version_id': versionId,
    'created_at': formatTimestamp(createdAt),
    'entries': entries.map((e) => e.toJson()).toList(),
    'total_size': totalSize,
    'manifest_hash': manifestHash,
    if (deltaStats != null) 'delta_stats': deltaStats!.toJson(),
  });
}

enum QueueState {
  pending,
  inFlight,
  failed,
  acked;

  String get wireName => switch (this) {
    QueueState.inFlight => 'in_flight',
    _ => name,
  };

  static QueueState fromWire(String value) => QueueState.values.firstWhere(
    (s) => s.wireName == value,
    orElse: () => throw FormatException('Unknown queue state', value),
  );
}

/// `#/$defs/QueuedOperation`.
class QueuedOperation with JsonEquatable {
  const QueuedOperation({
    required this.operation,
    required this.attempts,
    required this.state,
    this.nextAttemptAt,
    this.lastError,
  });

  factory QueuedOperation.fromJson(Json json) => QueuedOperation(
    operation: Operation.fromJson(requireField<Json>(json, 'operation')),
    attempts: requireField<int>(json, 'attempts'),
    state: QueueState.fromWire(requireField<String>(json, 'state')),
    nextAttemptAt: json['next_attempt_at'] == null
        ? null
        : parseTimestamp(json['next_attempt_at'], 'next_attempt_at'),
    lastError: optionalField<String>(json, 'last_error'),
  );

  final Operation operation;
  final int attempts;
  final QueueState state;
  final DateTime? nextAttemptAt;
  final String? lastError;

  @override
  Json toJson() => compact({
    'operation': operation.toJson(),
    'attempts': attempts,
    'state': state.wireName,
    'next_attempt_at': nextAttemptAt == null
        ? null
        : formatTimestamp(nextAttemptAt!),
    'last_error': lastError,
  });
}

/// Result of `cv_sync_import`: `{"imported","skipped","conflict_branches"}`.
class ImportResult with JsonEquatable {
  const ImportResult({
    required this.imported,
    required this.skipped,
    this.conflictBranches = const [],
    this.deltaStats,
  });

  factory ImportResult.fromJson(Json json) => ImportResult(
    deltaStats: DeltaStats.fromResult(json),
    imported: requireField<int>(json, 'imported'),
    skipped: requireField<int>(json, 'skipped'),
    conflictBranches: parseList(
      json['conflict_branches'],
      Branch.fromJson,
      'conflict_branches',
    ),
  );

  final int imported;
  final int skipped;
  final List<Branch> conflictBranches;
  final DeltaStats? deltaStats;

  @override
  Json toJson() => {
    'imported': imported,
    if (deltaStats != null) 'delta_stats': deltaStats!.toJson(),
    'skipped': skipped,
    'conflict_branches': conflictBranches.map((b) => b.toJson()).toList(),
  };
}

/// Progress callback payload (`cv_progress_fn`): short ASCII `phase` such as
/// "scan", "hash", "restore"; `total` is 0 when unknown.
class ProgressEvent with JsonEquatable {
  const ProgressEvent({
    required this.phase,
    required this.done,
    required this.total,
  });

  factory ProgressEvent.fromJson(Json json) => ProgressEvent(
    phase: requireField<String>(json, 'phase'),
    done: requireField<int>(json, 'done'),
    total: requireField<int>(json, 'total'),
  );

  final String phase;
  final int done;
  final int total;

  /// 0..1, or null when [total] is unknown.
  double? get fraction => total <= 0 ? null : (done / total).clamp(0.0, 1.0);

  @override
  Json toJson() => {'phase': phase, 'done': done, 'total': total};
}
