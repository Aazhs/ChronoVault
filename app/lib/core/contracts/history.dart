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
