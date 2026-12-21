import 'json_util.dart';

/// `#/$defs/Version`: an immutable node of the version tree.
class Version with JsonEquatable {
  const Version({
    required this.id,
    required this.parentIds,
    required this.branchId,
    required this.lamport,
    required this.createdAt,
    this.operationId,
    this.manifestId,
    this.label,
    this.operationHash,
    this.versionHash,
  });

  factory Version.fromJson(Json json) => Version(
    id: requireField<String>(json, 'id'),
    parentIds: List.unmodifiable(
      (json['parent_ids'] as List? ?? const []).cast<String>(),
    ),
    branchId: requireField<String>(json, 'branch_id'),
    operationId: optionalField<String>(json, 'operation_id'),
    manifestId: optionalField<String>(json, 'manifest_id'),
    label: optionalField<String>(json, 'label'),
    lamport: requireField<int>(json, 'lamport'),
    createdAt: parseTimestamp(json['created_at'], 'created_at'),
    operationHash: optionalField<String>(json, 'operation_hash'),
    versionHash: optionalField<String>(json, 'version_hash'),
  );

  final String id;

  /// Empty for the root version; two entries for a merge.
  final List<String> parentIds;
  final String branchId;
  final String? operationId;
  final String? manifestId;
  final String? label;
  final int lamport;
  final DateTime createdAt;

  /// CV-14 tamper-evident hashes (optional; absent in the mock).
  final String? operationHash;
  final String? versionHash;

  String? get firstParentId => parentIds.isEmpty ? null : parentIds.first;
  bool get isRoot => parentIds.isEmpty;

  @override
  Json toJson() => compact({
    'id': id,
    'parent_ids': parentIds,
    'branch_id': branchId,
    'operation_id': operationId,
    'manifest_id': manifestId,
    'label': label,
    'lamport': lamport,
    'created_at': formatTimestamp(createdAt),
    'operation_hash': operationHash,
    'version_hash': versionHash,
  });
}

enum BranchOrigin {
  main,
  user,
  conflict;

  String get wireName => name;

  static BranchOrigin fromWire(String value) => BranchOrigin.values.firstWhere(
    (o) => o.name == value,
    orElse: () => throw FormatException('Unknown branch origin', value),
  );
}

/// `#/$defs/Branch`.
class Branch with JsonEquatable {
  const Branch({
    required this.id,
    required this.name,
    required this.headVersionId,
    required this.origin,
    required this.createdAt,
    this.baseVersionId,
  });

  factory Branch.fromJson(Json json) => Branch(
    id: requireField<String>(json, 'id'),
    name: requireField<String>(json, 'name'),
    headVersionId: requireField<String>(json, 'head_version_id'),
    baseVersionId: optionalField<String>(json, 'base_version_id'),
    origin: BranchOrigin.fromWire(requireField<String>(json, 'origin')),
    createdAt: parseTimestamp(json['created_at'], 'created_at'),
  );

  final String id;
  final String name;
  final String headVersionId;
  final String? baseVersionId;
  final BranchOrigin origin;
  final DateTime createdAt;

  Branch copyWith({String? headVersionId}) => Branch(
    id: id,
    name: name,
    headVersionId: headVersionId ?? this.headVersionId,
    baseVersionId: baseVersionId,
    origin: origin,
    createdAt: createdAt,
  );

  @override
  Json toJson() => compact({
    'id': id,
    'name': name,
    'head_version_id': headVersionId,
    'base_version_id': baseVersionId,
    'origin': origin.wireName,
    'created_at': formatTimestamp(createdAt),
  });
}

/// Result of `cv_history`.
class HistorySnapshot with JsonEquatable {
  const HistorySnapshot({
    required this.head,
    required this.currentBranch,
    required this.branches,
    required this.versions,
  });

  factory HistorySnapshot.fromJson(Json json) => HistorySnapshot(
    head: requireField<String>(json, 'head'),
    currentBranch: requireField<String>(json, 'current_branch'),
    branches: parseList(json['branches'], Branch.fromJson, 'branches'),
    versions: parseList(json['versions'], Version.fromJson, 'versions'),
  );

  /// Id of the checked-out [Version].
  final String head;

  /// Id of the current [Branch].
  final String currentBranch;
  final List<Branch> branches;
  final List<Version> versions;

  Version? versionById(String id) {
    for (final v in versions) {
      if (v.id == id) return v;
    }
    return null;
  }

  Branch? branchById(String id) {
    for (final b in branches) {
      if (b.id == id) return b;
    }
    return null;
  }

  @override
  Json toJson() => {
    'head': head,
    'current_branch': currentBranch,
    'branches': branches.map((e) => e.toJson()).toList(),
    'versions': versions.map((e) => e.toJson()).toList(),
  };
}

/// Result of `cv_engine_open_workspace` / `cv_workspace_info`.
class WorkspaceInfo with JsonEquatable {
  const WorkspaceInfo({
    required this.workspaceId,
    required this.deviceId,
    required this.workspaceRoot,
    required this.stateDir,
    required this.rootVersionId,
    required this.head,
    required this.currentBranch,
    required this.versionCount,
    required this.pendingCount,
    this.abiVersion = 1,
  });

  factory WorkspaceInfo.fromJson(Json json) => WorkspaceInfo(
    abiVersion: optionalField<int>(json, 'abi_version') ?? 1,
    workspaceId: requireField<String>(json, 'workspace_id'),
    deviceId: requireField<String>(json, 'device_id'),
    workspaceRoot: requireField<String>(json, 'workspace_root'),
    stateDir: requireField<String>(json, 'state_dir'),
    rootVersionId: requireField<String>(json, 'root_version_id'),
    head: requireField<String>(json, 'head'),
    currentBranch: requireField<String>(json, 'current_branch'),
    versionCount: requireField<int>(json, 'version_count'),
    pendingCount: requireField<int>(json, 'pending_count'),
  );

  final int abiVersion;

  /// Shared by every device of the workspace; equals the Supabase
  /// `workspaces.id` once the workspace is linked to the cloud.
  final String workspaceId;
  final String deviceId;
  final String workspaceRoot;
  final String stateDir;
  final String rootVersionId;
  final String head;
  final String currentBranch;
  final int versionCount;
  final int pendingCount;

  @override
  Json toJson() => {
    'abi_version': abiVersion,
    'workspace_id': workspaceId,
    'device_id': deviceId,
    'workspace_root': workspaceRoot,
    'state_dir': stateDir,
    'root_version_id': rootVersionId,
    'head': head,
    'current_branch': currentBranch,
    'version_count': versionCount,
    'pending_count': pendingCount,
  };
}

/// Result of `cv_verify` (CV-14).
class VerifyResult with JsonEquatable {
  const VerifyResult({
    required this.ok,
    required this.versions,
    required this.operations,
  });

  factory VerifyResult.fromJson(Json json) => VerifyResult(
    ok: requireField<bool>(json, 'ok'),
    versions: requireField<int>(json, 'versions'),
    operations: requireField<int>(json, 'operations'),
  );

  final bool ok;
  final int versions;
  final int operations;

  @override
  Json toJson() => {'ok': ok, 'versions': versions, 'operations': operations};
}
