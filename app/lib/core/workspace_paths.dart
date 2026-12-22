import 'dart:io';

import 'package:path/path.dart' as p;

import 'contracts/contracts.dart';
import 'core_service.dart';

// Prune before traversing, matching the native workspace scanner.
const _ignoredNames = {'.chronovault', '.ds_store', 'thumbs.db', '.git'};
const _generatedDirectories = {
  '.cache',
  '.dart_tool',
  '.gradle',
  '.temp',
  'build',
  'builds',
  'deriveddata',
  'node_modules',
  'pods',
  'target',
  '__pycache__',
};

bool _generatedDirectory(String name) =>
    _generatedDirectories.contains(name) ||
    name.startsWith('build-') ||
    name.startsWith('cmake-build-');

bool ignoredWorkspacePath(String path) {
  final parts = path.toLowerCase().split('/');
  return parts.any(_ignoredNames.contains) ||
      parts.take(parts.length - 1).any(_generatedDirectory);
}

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
    final pending = [dir];
    while (pending.isNotEmpty) {
      await for (final entity in pending.removeLast().list(
        followLinks: false,
      )) {
        final name = p.basename(entity.path).toLowerCase();
        if (_ignoredNames.contains(name) ||
            (normalizedState != null &&
                p.equals(normalizedState, entity.path))) {
          continue;
        }
        if (entity is Directory) {
          if (!_generatedDirectory(name)) {
            pending.add(entity);
          }
        } else if (entity is File) {
          final rel = p.relative(entity.path, from: root);
          final stat = await entity.stat();
          out.add(WorkspaceFile(path: p.split(rel).join('/'), size: stat.size));
        }
      }
    }
  } on FileSystemException catch (e) {
    throw CoreException(CoreErrorCode.ioError, e.message);
  }
  out.sort((a, b) => a.path.compareTo(b.path));
  return out;
}
