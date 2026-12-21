import 'json_util.dart';

enum FileStatus {
  added,
  removed,
  modified,
  renamed,
  unchanged;

  String get wireName => name;

  static FileStatus fromWire(String value) => FileStatus.values.firstWhere(
    (s) => s.name == value,
    orElse: () => throw FormatException('Unknown file status', value),
  );
}

/// One unified-diff hunk. Each line is prefixed with ' ', '+' or '-'.
class DiffHunk with JsonEquatable {
  const DiffHunk({
    required this.oldStart,
    required this.oldLines,
    required this.newStart,
    required this.newLines,
    required this.lines,
  });

  factory DiffHunk.fromJson(Json json) => DiffHunk(
    oldStart: requireField<int>(json, 'old_start'),
    oldLines: requireField<int>(json, 'old_lines'),
    newStart: requireField<int>(json, 'new_start'),
    newLines: requireField<int>(json, 'new_lines'),
    lines: List.unmodifiable((json['lines'] as List).cast<String>()),
  );

  final int oldStart;
  final int oldLines;
  final int newStart;
  final int newLines;
  final List<String> lines;

  @override
  Json toJson() => {
    'old_start': oldStart,
    'old_lines': oldLines,
    'new_start': newStart,
    'new_lines': newLines,
    'lines': lines,
  };
}

/// `#/$defs/FileChange`.
class FileChange with JsonEquatable {
  const FileChange({
    required this.path,
    required this.status,
    this.oldPath,
    this.oldHash,
    this.newHash,
    this.isBinary = false,
    this.hunks,
  });

  factory FileChange.fromJson(Json json) => FileChange(
    path: requireField<String>(json, 'path'),
    oldPath: optionalField<String>(json, 'old_path'),
    status: FileStatus.fromWire(requireField<String>(json, 'status')),
    oldHash: optionalField<String>(json, 'old_hash'),
    newHash: optionalField<String>(json, 'new_hash'),
    isBinary: optionalField<bool>(json, 'is_binary') ?? false,
    hunks: json['hunks'] == null
        ? null
        : parseList(json['hunks'], DiffHunk.fromJson, 'hunks'),
  );

  final String path;
  final String? oldPath;
  final FileStatus status;
  final String? oldHash;
  final String? newHash;
  final bool isBinary;

  /// Null for binary or unchanged files.
  final List<DiffHunk>? hunks;

  @override
  Json toJson() => compact({
    'path': path,
    'old_path': oldPath,
    'status': status.wireName,
    'old_hash': oldHash,
    'new_hash': newHash,
    'is_binary': isBinary,
    'hunks': hunks?.map((h) => h.toJson()).toList(),
  });
}

/// `#/$defs/VersionComparison`.
class VersionComparison with JsonEquatable {
  const VersionComparison({
    required this.fromVersionId,
    required this.toVersionId,
    required this.files,
    this.commonAncestorId,
  });

  factory VersionComparison.fromJson(Json json) => VersionComparison(
    fromVersionId: requireField<String>(json, 'from_version_id'),
    toVersionId: requireField<String>(json, 'to_version_id'),
    commonAncestorId: optionalField<String>(json, 'common_ancestor_id'),
    files: parseList(json['files'], FileChange.fromJson, 'files'),
  );

  final String fromVersionId;
  final String toVersionId;
  final String? commonAncestorId;
  final List<FileChange> files;

  Iterable<FileChange> get changedFiles =>
      files.where((f) => f.status != FileStatus.unchanged);

  @override
  Json toJson() => compact({
    'from_version_id': fromVersionId,
    'to_version_id': toVersionId,
    'common_ancestor_id': commonAncestorId,
    'files': files.map((f) => f.toJson()).toList(),
  });
}
