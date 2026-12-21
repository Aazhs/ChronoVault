import 'history.dart';
import 'json_util.dart';
import 'operation.dart';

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
    this.versionId,
  });

  factory SnapshotManifest.fromJson(Json json) => SnapshotManifest(
    id: requireField<String>(json, 'id'),
    workspaceId: requireField<String>(json, 'workspace_id'),
    versionId: optionalField<String>(json, 'version_id'),
    createdAt: parseTimestamp(json['created_at'], 'created_at'),
    entries: parseList(json['entries'], ManifestEntry.fromJson, 'entries'),
    totalSize: requireField<int>(json, 'total_size'),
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

  @override
  Json toJson() => compact({
    'id': id,
    'workspace_id': workspaceId,
    'version_id': versionId,
    'created_at': formatTimestamp(createdAt),
    'entries': entries.map((e) => e.toJson()).toList(),
    'total_size': totalSize,
    'manifest_hash': manifestHash,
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
  });

  factory ImportResult.fromJson(Json json) => ImportResult(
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

  @override
  Json toJson() => {
    'imported': imported,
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
