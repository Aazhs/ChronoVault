import 'dart:io';

import 'package:path/path.dart' as p;

import 'contracts/contracts.dart';
import 'core_service.dart';

/// Names the core never tracks (its own state dir when it lives inside the
/// workspace, plus OS clutter).
const _ignoredNames = {'.chronovault', '.DS_Store', 'Thumbs.db'};

/// Validates a workspace-relative POSIX [path] with the same rules as the core
/// (contracts: no leading `/`, no `\`, no drive prefix, no empty, `.` or `..`
/// segments) and returns the absolute path under [root].
String resolveWorkspacePath(String root, String path) {
  final bad =
      path.isEmpty ||
      path.startsWith('/') ||
      path.contains(r'\') ||
      RegExp(r'^[A-Za-z]:').hasMatch(path) ||
      path.split('/').any((s) => s.isEmpty || s == '.' || s == '..') ||
      path.codeUnits.any((c) => c < 0x20);
  if (bad) {
    throw CoreException(
      CoreErrorCode.pathOutsideWorkspace,
      'Path must be workspace-relative: "$path"',
    );
  }
  final abs = p.normalize(p.join(root, p.joinAll(path.split('/'))));
  if (!p.isWithin(p.normalize(root), abs)) {
    throw CoreException(CoreErrorCode.pathOutsideWorkspace, path);
  }
  return abs;
}

/// Lists regular files under [root] as sorted workspace-relative POSIX paths.
/// Symlinks are not followed (they could point outside the workspace) and
/// [stateDir] is skipped when it lives inside the workspace.
Future<List<WorkspaceFile>> listWorkspaceFiles(
  String root, {
  String? stateDir,
}) async {
  final dir = Directory(root);
  if (!await dir.exists()) {
    throw CoreException(CoreErrorCode.notFound, 'Workspace $root not found');
  }
  final normalizedState = stateDir == null ? null : p.normalize(stateDir);
  final out = <WorkspaceFile>[];
  try {
    await for (final entity in dir.list(recursive: true, followLinks: false)) {
      if (entity is! File) continue;
      final rel = p.relative(entity.path, from: root);
      final parts = p.split(rel);
      if (parts.any(_ignoredNames.contains)) continue;
      if (normalizedState != null &&
          (p.isWithin(normalizedState, entity.path) ||
              p.equals(normalizedState, entity.path))) {
        continue;
      }
      final stat = await entity.stat();
      out.add(WorkspaceFile(path: parts.join('/'), size: stat.size));
    }
  } on FileSystemException catch (e) {
    throw CoreException(CoreErrorCode.ioError, e.message);
  }
  out.sort((a, b) => a.path.compareTo(b.path));
  return out;
}
