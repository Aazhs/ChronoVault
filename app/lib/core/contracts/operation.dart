import 'dart:convert';

import 'json_util.dart';

/// Mirrors `#/$defs/OperationKind`.
enum OperationKind {
  create,
  edit,
  rename,
  move,
  delete,
  restore;

  String get wireName => name;

  static OperationKind fromWire(String value) =>
      OperationKind.values.firstWhere(
        (k) => k.name == value,
        orElse: () => throw FormatException('Unknown operation kind', value),
      );
}

/// What the UI asks the core to do (`cv_execute` input).
class OperationRequest with JsonEquatable {
  const OperationRequest({
    required this.kind,
    required this.path,
    this.newPath,
    this.contentBase64,
    this.restoreFromVersionId,
  });

  /// Create a file with UTF-8 text [content].
  factory OperationRequest.create(String path, String content) =>
      OperationRequest(
        kind: OperationKind.create,
        path: path,
        contentBase64: base64Encode(utf8.encode(content)),
      );

  /// Replace a file's content with UTF-8 text [content].
  factory OperationRequest.edit(String path, String content) =>
      OperationRequest(
        kind: OperationKind.edit,
        path: path,
        contentBase64: base64Encode(utf8.encode(content)),
      );

  factory OperationRequest.rename(String path, String newPath) =>
      OperationRequest(
        kind: OperationKind.rename,
        path: path,
        newPath: newPath,
      );

  factory OperationRequest.move(String path, String newPath) =>
      OperationRequest(kind: OperationKind.move, path: path, newPath: newPath);

  factory OperationRequest.delete(String path) =>
      OperationRequest(kind: OperationKind.delete, path: path);

  factory OperationRequest.restore(String path, String fromVersionId) =>
      OperationRequest(
        kind: OperationKind.restore,
        path: path,
        restoreFromVersionId: fromVersionId,
      );

  factory OperationRequest.fromJson(Json json) => OperationRequest(
    kind: OperationKind.fromWire(requireField<String>(json, 'kind')),
    path: requireField<String>(json, 'path'),
    newPath: optionalField<String>(json, 'new_path'),
    contentBase64: optionalField<String>(json, 'content_base64'),
    restoreFromVersionId: optionalField<String>(
      json,
      'restore_from_version_id',
    ),
  );

  final OperationKind kind;
  final String path;
  final String? newPath;
  final String? contentBase64;
  final String? restoreFromVersionId;

  /// Decoded UTF-8 content for create/edit requests, if present.
  String? get contentText =>
      contentBase64 == null ? null : utf8.decode(base64Decode(contentBase64!));

  @override
  Json toJson() => compact({
    'kind': kind.wireName,
    'path': path,
    'new_path': newPath,
    'content_base64': contentBase64,
    'restore_from_version_id': restoreFromVersionId,
  });
}

/// An applied, immutable operation (`#/$defs/Operation`).
class Operation with JsonEquatable {
  const Operation({
    required this.id,
    required this.workspaceId,
    required this.deviceId,
    required this.kind,
    required this.path,
    required this.versionId,
    required this.lamport,
    required this.createdAt,
    required this.idempotencyKey,
    this.newPath,
    this.parentVersionId,
    this.beforeHash,
    this.afterHash,
    this.restoreFromVersionId,
    this.revertsOperationId,
    this.versionHash,
  });

  factory Operation.fromJson(Json json) => Operation(
    id: requireField<String>(json, 'id'),
    workspaceId: requireField<String>(json, 'workspace_id'),
    deviceId: requireField<String>(json, 'device_id'),
    kind: OperationKind.fromWire(requireField<String>(json, 'kind')),
    path: requireField<String>(json, 'path'),
    newPath: optionalField<String>(json, 'new_path'),
    parentVersionId: optionalField<String>(json, 'parent_version_id'),
    versionId: requireField<String>(json, 'version_id'),
    beforeHash: optionalField<String>(json, 'before_hash'),
    afterHash: optionalField<String>(json, 'after_hash'),
    restoreFromVersionId: optionalField<String>(
      json,
      'restore_from_version_id',
    ),
    revertsOperationId: optionalField<String>(json, 'reverts_operation_id'),
    lamport: requireField<int>(json, 'lamport'),
    createdAt: parseTimestamp(json['created_at'], 'created_at'),
    idempotencyKey: requireField<String>(json, 'idempotency_key'),
    versionHash: optionalField<String>(json, 'version_hash'),
  );

  final String id;
  final String workspaceId;
  final String deviceId;
  final OperationKind kind;
  final String path;
  final String? newPath;

  /// Null only for the first operation of a workspace.
  final String? parentVersionId;
  final String versionId;
  final String? beforeHash;
  final String? afterHash;
  final String? restoreFromVersionId;

  /// Set when this operation is the inverse produced by undo (or the
  /// re-application produced by redo).
  final String? revertsOperationId;
  final int lamport;
  final DateTime createdAt;

  /// `<device_id>:<lamport>`.
  final String idempotencyKey;

  /// Tamper-evident hash of the version this operation created (CV-14).
  /// Optional: older clients and the mock may omit it.
  final String? versionHash;

  OperationSummary get summary => OperationSummary(
    id: id,
    kind: kind,
    path: path,
    newPath: newPath,
    createdAt: createdAt,
  );

  @override
  Json toJson() =>
      compact({
          'id': id,
          'workspace_id': workspaceId,
          'device_id': deviceId,
          'kind': kind.wireName,
          'path': path,
          'new_path': newPath,
          'parent_version_id': parentVersionId,
          'version_id': versionId,
          'before_hash': beforeHash,
          'after_hash': afterHash,
          'restore_from_version_id': restoreFromVersionId,
          'reverts_operation_id': revertsOperationId,
          'lamport': lamport,
          'created_at': formatTimestamp(createdAt),
          'idempotency_key': idempotencyKey,
          'version_hash': versionHash,
        })
        // The schema allows explicit nulls for these; the core emits them.
        ..putIfAbsent('parent_version_id', () => null)
        ..putIfAbsent('before_hash', () => null)
        ..putIfAbsent('after_hash', () => null);
}

/// `#/$defs/OperationSummary`.
class OperationSummary with JsonEquatable {
  const OperationSummary({
    required this.id,
    required this.kind,
    required this.path,
    required this.createdAt,
    this.newPath,
  });

  factory OperationSummary.fromJson(Json json) => OperationSummary(
    id: requireField<String>(json, 'id'),
    kind: OperationKind.fromWire(requireField<String>(json, 'kind')),
    path: requireField<String>(json, 'path'),
    newPath: optionalField<String>(json, 'new_path'),
    createdAt: parseTimestamp(json['created_at'], 'created_at'),
  );

  final String id;
  final OperationKind kind;
  final String path;
  final String? newPath;
  final DateTime createdAt;

  @override
  Json toJson() => compact({
    'id': id,
    'kind': kind.wireName,
    'path': path,
    'new_path': newPath,
    'created_at': formatTimestamp(createdAt),
  });
}

/// `#/$defs/StackState`: undo/redo stacks, top of stack first.
class StackState with JsonEquatable {
  const StackState({
    this.undo = const [],
    this.redo = const [],
    this.canUndo = false,
    this.canRedo = false,
  });

  factory StackState.fromJson(Json json) {
    final undo = parseList(json['undo'], OperationSummary.fromJson, 'undo');
    final redo = parseList(json['redo'], OperationSummary.fromJson, 'redo');
    return StackState(
      undo: undo,
      redo: redo,
      canUndo: optionalField<bool>(json, 'can_undo') ?? undo.isNotEmpty,
      canRedo: optionalField<bool>(json, 'can_redo') ?? redo.isNotEmpty,
    );
  }

  final List<OperationSummary> undo;
  final List<OperationSummary> redo;
  final bool canUndo;
  final bool canRedo;

  @override
  Json toJson() => {
    'undo': undo.map((e) => e.toJson()).toList(),
    'redo': redo.map((e) => e.toJson()).toList(),
    'can_undo': canUndo,
    'can_redo': canRedo,
  };
}

/// Result of `cv_execute` / `cv_undo` / `cv_redo`: `{"operation", "stacks"}`.
class OperationResult with JsonEquatable {
  const OperationResult({required this.operation, required this.stacks});

  factory OperationResult.fromJson(Json json) => OperationResult(
    operation: Operation.fromJson(requireField<Json>(json, 'operation')),
    stacks: StackState.fromJson(requireField<Json>(json, 'stacks')),
  );

  final Operation operation;
  final StackState stacks;

  @override
  Json toJson() => {'operation': operation.toJson(), 'stacks': stacks.toJson()};
}
