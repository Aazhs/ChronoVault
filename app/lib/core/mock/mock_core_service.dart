import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:uuid/uuid.dart';

import '../contracts/contracts.dart';
import '../core_service.dart';
import 'line_diff.dart';

String _hashOf(String content) =>
    'sha256:${sha256.convert(utf8.encode(content))}';

class _Change {
  const _Change(this.path, this.before, this.after);
  final String path;
  final String? before;
  final String? after;
}

class _Effect {
  const _Effect({
    required this.kind,
    required this.path,
    required this.changes,
    this.newPath,
    this.restoreFromVersionId,
  });

  final OperationKind kind;
  final String path;
  final String? newPath;
  final String? restoreFromVersionId;
  final List<_Change> changes;

  /// The concrete inverse, as a new effect (undo records real operations).
  _Effect inverse() {
    final inv = [
      for (final c in changes.reversed) _Change(c.path, c.after, c.before),
    ];
    if (newPath != null) {
      return _Effect(
        kind: OperationKind.rename,
        path: newPath!,
        newPath: path,
        changes: inv,
      );
    }
    final c = inv.first;
    final kind = c.after == null
        ? OperationKind.delete
        : c.before == null
        ? OperationKind.create
        : OperationKind.edit;
    // Inverse of a multi-file restore stays a restore of the same scope.
    if (changes.length > 1) {
      return _Effect(kind: OperationKind.restore, path: path, changes: inv);
    }
    return _Effect(kind: kind, path: path, changes: [inv.first]);
  }
}

class _StackEntry {
  const _StackEntry(this.operation, this.effect);
  final Operation operation;
  final _Effect effect;
}

class _QueueItem {
  _QueueItem(this.operation);
  final Operation operation;
  QueueState state = QueueState.pending;
}

/// Functional in-memory [CoreService] with the same observable behaviour as
/// the native core's contract: real undo/redo stacks recording inverse
/// operations, a version tree with branches (auto-branch on divergent
/// commit), line diffs, simulated progress/cancellation and the documented
/// error codes. Intended as the default service for UI work and tests.
class MockCoreService implements CoreService {
  MockCoreService({
    this.seedDemo = true,
    this.stepDelay = const Duration(milliseconds: 40),
    DateTime Function()? clock,
  }) : _clock = clock ?? (() => DateTime.now().toUtc());

  /// Populate a demo workspace on [open] (see [_seed]).
  final bool seedDemo;

  /// Delay per simulated progress step of long operations.
  final Duration stepDelay;
  final DateTime Function() _clock;
  static const _uuid = Uuid();

  final StreamController<CoreEvent> _events = StreamController.broadcast();

  bool _open = false;
  String _workspaceId = '';
  String _deviceId = '';
  String _workspaceRoot = '';
  String _stateDir = '';
  int _lamport = 0;
  int _revision = 0;

  Map<String, String> _files = {};
  final List<Version> _versions = [];
  final Map<String, Map<String, String>> _versionFiles = {};
  final List<Branch> _branches = [];
  String _head = '';
  String _currentBranch = '';
  final List<_StackEntry> _undo = []; // top = last
  final List<_StackEntry> _redo = [];
  final Map<String, Operation> _operations = {};
  final List<_QueueItem> _queue = [];

  @override
  bool get isOpen => _open;

  @override
  Stream<CoreEvent> get events => _events.stream;

  // ---- lifecycle -----------------------------------------------------------

  @override
  Future<WorkspaceInfo> open({
    required String workspaceRoot,
    required String stateDir,
    required String deviceId,
    String? workspaceId,
  }) async {
    if (workspaceRoot.isEmpty || deviceId.isEmpty) {
      throw const CoreException(
        CoreErrorCode.invalidArgument,
        'workspaceRoot and deviceId are required',
      );
    }
    _reset();
    _open = true;
    _deviceId = deviceId;
    _workspaceRoot = workspaceRoot;
    _stateDir = stateDir;
    _workspaceId = (workspaceId == null || workspaceId.isEmpty)
        ? const Uuid().v5(Namespace.url.value, workspaceRoot)
        : workspaceId;
    if (seedDemo) await _seed();
    _emit('open');
    return workspaceInfo();
  }

  @override
  Future<WorkspaceInfo> workspaceInfo() async {
    _requireOpen();
    return WorkspaceInfo(
      workspaceId: _workspaceId,
      deviceId: _deviceId,
      workspaceRoot: _workspaceRoot,
      stateDir: _stateDir,
      rootVersionId: _versions.isEmpty ? '' : _versions.first.id,
      head: _head,
      currentBranch: _currentBranch,
      versionCount: _versions.length,
      pendingCount: _queue.where((q) => q.state != QueueState.acked).length,
    );
  }

  @override
  Future<VerifyResult> verify() async {
    _requireOpen();
    return VerifyResult(
      ok: true,
      versions: _versions.length,
      operations: _operations.length,
    );
  }

  @override
  Future<void> close() async {
    _open = false;
  }

  void _reset() {
    _files = {};
    _versions.clear();
    _versionFiles.clear();
    _branches.clear();
    _head = '';
    _currentBranch = '';
    _undo.clear();
    _redo.clear();
    _operations.clear();
    _queue.clear();
    _lamport = 0;
  }

  void _requireOpen() {
    if (!_open) {
      throw const CoreException(
        CoreErrorCode.invalidState,
        'Engine is not open',
      );
    }
  }

  void _emit(String reason) {
    if (_events.isClosed) return;
    _events.add(CoreStateChanged(++_revision, reason));
  }

  @override
  Future<void> dispose() async {
    _open = false;
    await _events.close();
  }

  // ---- operations ----------------------------------------------------------

  @override
  Future<OperationResult> execute(OperationRequest request) async {
    _requireOpen();
    final effect = _planRequest(request);
    final op = _commit(effect);
    _undo.add(_StackEntry(op, effect));
    _redo.clear();
    _emit('execute');
    return OperationResult(operation: op, stacks: _stacks());
  }

  @override
  Future<OperationResult> undo() async {
    _requireOpen();
    if (_undo.isEmpty) {
      throw const CoreException(
        CoreErrorCode.stackUnderflow,
        'Undo stack is empty',
      );
    }
    final entry = _undo.last;
    final op = _commit(entry.effect.inverse(), revertsId: entry.operation.id);
    _undo.removeLast();
    _redo.add(entry);
    _emit('undo');
    return OperationResult(operation: op, stacks: _stacks());
  }

  @override
  Future<OperationResult> redo() async {
    _requireOpen();
    if (_redo.isEmpty) {
      throw const CoreException(
        CoreErrorCode.stackUnderflow,
        'Redo stack is empty',
      );
    }
    final entry = _redo.last;
    final op = _commit(entry.effect, revertsId: entry.operation.id);
    _redo.removeLast();
    _undo.add(entry);
    _emit('redo');
    return OperationResult(operation: op, stacks: _stacks());
  }

  @override
  Future<StackState> stackState() async {
    _requireOpen();
    return _stacks();
  }

  StackState _stacks() => StackState(
    undo: [for (final e in _undo.reversed) e.operation.summary],
    redo: [for (final e in _redo.reversed) e.operation.summary],
    canUndo: _undo.isNotEmpty,
    canRedo: _redo.isNotEmpty,
  );

  String _validPath(String path) {
    final bad =
        path.isEmpty ||
        path.startsWith('/') ||
        path.contains('\\') ||
        RegExp(r'^[A-Za-z]:').hasMatch(path) ||
        path.split('/').any((s) => s.isEmpty || s == '.' || s == '..');
    if (bad) {
      throw CoreException(
        CoreErrorCode.pathOutsideWorkspace,
        'Path must be workspace-relative: "$path"',
      );
    }
    return path;
  }

  _Effect _planRequest(OperationRequest r) {
    final path = _validPath(r.path);
    switch (r.kind) {
      case OperationKind.create:
        final content = _requireContent(r);
        if (_files.containsKey(path)) {
          throw CoreException(CoreErrorCode.alreadyExists, '$path exists');
        }
        return _Effect(
          kind: r.kind,
          path: path,
          changes: [_Change(path, null, content)],
        );
      case OperationKind.edit:
        final content = _requireContent(r);
        final old = _files[path];
        if (old == null) {
          throw CoreException(CoreErrorCode.notFound, '$path not found');
        }
        return _Effect(
          kind: r.kind,
          path: path,
          changes: [_Change(path, old, content)],
        );
      case OperationKind.delete:
        final old = _files[path];
        if (old == null) {
          throw CoreException(CoreErrorCode.notFound, '$path not found');
        }
        return _Effect(
          kind: r.kind,
          path: path,
          changes: [_Change(path, old, null)],
        );
      case OperationKind.rename:
      case OperationKind.move:
        final target = r.newPath;
        if (target == null) {
          throw const CoreException(
            CoreErrorCode.invalidArgument,
            'new_path is required',
          );
        }
        _validPath(target);
        final old = _files[path];
        if (old == null) {
          throw CoreException(CoreErrorCode.notFound, '$path not found');
        }
        if (_files.containsKey(target) || target == path) {
          throw CoreException(CoreErrorCode.alreadyExists, '$target exists');
        }
        return _Effect(
          kind: r.kind,
          path: path,
          newPath: target,
          changes: [_Change(path, old, null), _Change(target, null, old)],
        );
      case OperationKind.restore:
        final from = r.restoreFromVersionId;
        if (from == null) {
          throw const CoreException(
            CoreErrorCode.invalidArgument,
            'restore_from_version_id is required',
          );
        }
        final snap = _versionFiles[from];
        if (snap == null) {
          throw CoreException(CoreErrorCode.notFound, 'Version $from');
        }
        final cur = _files[path];
        final then = snap[path];
        if (cur == null && then == null) {
          throw CoreException(CoreErrorCode.notFound, '$path not in version');
        }
        if (cur == then) {
          throw const CoreException(
            CoreErrorCode.invalidState,
            'File already matches that version',
          );
        }
        return _Effect(
          kind: r.kind,
          path: path,
          restoreFromVersionId: from,
          changes: [_Change(path, cur, then)],
        );
    }
  }

  String _requireContent(OperationRequest r) {
    final b64 = r.contentBase64;
    if (b64 == null) {
      throw const CoreException(
        CoreErrorCode.invalidArgument,
        'content_base64 is required',
      );
    }
    try {
      return utf8.decode(base64Decode(b64));
    } on FormatException {
      throw const CoreException(
        CoreErrorCode.invalidArgument,
        'content_base64 is not valid UTF-8 base64 (mock supports text only)',
      );
    }
  }

  /// Applies [effect] to the working tree and records Operation + Version.
  Operation _commit(_Effect effect, {String? revertsId}) {
    // Preconditions: the tree must still look like it did when planned.
    for (final c in effect.changes) {
      if (_files[c.path] != c.before) {
        throw CoreException(
          CoreErrorCode.invalidState,
          '${c.path} changed since the operation was recorded',
        );
      }
    }
    final branch = _branchForCommit();
    for (final c in effect.changes) {
      if (c.after == null) {
        _files.remove(c.path);
      } else {
        _files[c.path] = c.after!;
      }
    }
    return _record(
      effect: effect,
      branchId: branch.id,
      revertsId: revertsId,
      parentId: _head.isEmpty ? null : _head,
    );
  }

  /// The branch the next commit lands on; creates `main` for the first commit
  /// and an auto-branch when the head is not the tip of the current branch.
  Branch _branchForCommit() {
    final now = _clock();
    if (_branches.isEmpty) {
      final main = Branch(
        id: _uuid.v4(),
        name: 'main',
        headVersionId: '',
        origin: BranchOrigin.main,
        createdAt: now,
      );
      _branches.add(main);
      _currentBranch = main.id;
      return main;
    }
    final current = _branches.firstWhere((b) => b.id == _currentBranch);
    if (current.headVersionId == _head) return current;
    var n = 1;
    while (_branches.any((b) => b.name == 'branch-$n')) {
      n++;
    }
    final auto = Branch(
      id: _uuid.v4(),
      name: 'branch-$n',
      headVersionId: _head,
      baseVersionId: _head,
      origin: BranchOrigin.user,
      createdAt: now,
    );
    _branches.add(auto);
    _currentBranch = auto.id;
    return auto;
  }

  Operation _record({
    required _Effect effect,
    required String branchId,
    required String? parentId,
    String? revertsId,
  }) {
    final now = _clock();
    final lamport = ++_lamport;
    final versionId = _uuid.v4();
    final opId = _uuid.v4();
    final before = effect.changes.first.before;
    final after = effect.changes.last.after;
    final op = Operation(
      id: opId,
      workspaceId: _workspaceId,
      deviceId: _deviceId,
      kind: effect.kind,
      path: effect.path,
      newPath: effect.newPath,
      parentVersionId: parentId,
      versionId: versionId,
      beforeHash: before == null ? null : _hashOf(before),
      afterHash: after == null ? null : _hashOf(after),
      restoreFromVersionId: effect.restoreFromVersionId,
      revertsOperationId: revertsId,
      lamport: lamport,
      createdAt: now,
      idempotencyKey: '$_deviceId:$lamport',
    );
    final version = Version(
      id: versionId,
      parentIds: parentId == null ? const [] : [parentId],
      branchId: branchId,
      operationId: opId,
      label: _label(effect, revertsId != null),
      lamport: lamport,
      createdAt: now,
    );
    _versions.add(version);
    _versionFiles[versionId] = Map.unmodifiable(Map.of(_files));
    _head = versionId;
    final i = _branches.indexWhere((b) => b.id == branchId);
    _branches[i] = _branches[i].copyWith(headVersionId: versionId);
    _operations[opId] = op;
    _queue.add(_QueueItem(op));
    return op;
  }

  String _label(_Effect e, bool reverted) {
    final base = switch (e.kind) {
      OperationKind.rename ||
      OperationKind.move => '${e.kind.name} ${e.path} -> ${e.newPath}',
      _ => '${e.kind.name} ${e.path}',
    };
    return reverted ? 'revert: $base' : base;
  }

  // ---- history -------------------------------------------------------------

  @override
  Future<HistorySnapshot> history() async {
    _requireOpen();
    return HistorySnapshot(
      head: _head,
      currentBranch: _currentBranch,
      branches: List.unmodifiable(_branches),
      versions: List.unmodifiable(_versions),
    );
  }

  @override
  Future<Branch> createBranch(String name, {String? fromVersionId}) async {
    _requireOpen();
    final trimmed = name.trim();
    if (trimmed.isEmpty || trimmed.length > 128) {
      throw const CoreException(
        CoreErrorCode.invalidArgument,
        'Branch name must be 1-128 characters',
      );
    }
    if (_branches.any((b) => b.name == trimmed)) {
      throw CoreException(CoreErrorCode.alreadyExists, 'Branch "$trimmed"');
    }
    final from = fromVersionId ?? _head;
    if (from.isEmpty) {
      throw const CoreException(CoreErrorCode.invalidState, 'No versions yet');
    }
    if (!_versionFiles.containsKey(from)) {
      throw CoreException(CoreErrorCode.notFound, 'Version $from');
    }
    final branch = Branch(
      id: _uuid.v4(),
      name: trimmed,
      headVersionId: from,
      baseVersionId: from,
      origin: BranchOrigin.user,
      createdAt: _clock(),
    );
    _branches.add(branch);
    // Like the native core: creating a branch does not switch to it.
    _emit('branch');
    return branch;
  }

  Future<void> _simulate(
    String phase,
    int total,
    CancelToken? cancel,
    ProgressCallback? onProgress,
  ) async {
    void report(int done) {
      final e = ProgressEvent(phase: phase, done: done, total: total);
      onProgress?.call(e);
      if (!_events.isClosed) _events.add(CoreProgress(e));
    }

    report(0);
    for (var i = 1; i <= total; i++) {
      await (stepDelay == Duration.zero
          ? Future<void>.value()
          : Future<void>.delayed(stepDelay));
      cancel?.throwIfCancelled();
      report(i);
    }
  }

  @override
  Future<String> checkout(
    String versionId, {
    CancelToken? cancel,
    ProgressCallback? onProgress,
  }) async {
    _requireOpen();
    final snap = _versionFiles[versionId];
    if (snap == null) {
      throw CoreException(CoreErrorCode.notFound, 'Version $versionId');
    }
    await _simulate(
      'restore',
      snap.length < 4 ? 4 : snap.length,
      cancel,
      onProgress,
    );
    final version = _versions.firstWhere((v) => v.id == versionId);
    Branch? pick() {
      final current = _branches.where((b) => b.id == _currentBranch);
      if (current.isNotEmpty && current.first.headVersionId == versionId) {
        return current.first;
      }
      for (final b in _branches) {
        if (b.id == version.branchId && b.headVersionId == versionId) return b;
      }
      for (final b in _branches) {
        if (b.headVersionId == versionId) return b;
      }
      return null;
    }

    _currentBranch = (pick()?.id) ?? version.branchId;
    _head = versionId;
    _files = Map.of(snap);
    _emit('checkout');
    return _head;
  }

  @override
  Future<Operation> restore(
    String versionId, {
    String? path,
    CancelToken? cancel,
    ProgressCallback? onProgress,
  }) async {
    _requireOpen();
    final snap = _versionFiles[versionId];
    if (snap == null) {
      throw CoreException(CoreErrorCode.notFound, 'Version $versionId');
    }
    final paths = path == null
        ? ({..._files.keys, ...snap.keys}.toList()..sort())
        : [_validPath(path)];
    final changes = [
      for (final p in paths)
        if (_files[p] != snap[p]) _Change(p, _files[p], snap[p]),
    ];
    if (changes.isEmpty) {
      if (path != null &&
          !_files.containsKey(path) &&
          !snap.containsKey(path)) {
        throw CoreException(CoreErrorCode.notFound, '$path not in version');
      }
      throw const CoreException(
        CoreErrorCode.invalidState,
        'Nothing to restore: already matches that version',
      );
    }
    await _simulate(
      'restore',
      changes.length < 4 ? 4 : changes.length,
      cancel,
      onProgress,
    );
    // Like the native core: one operation per changed file.
    late Operation last;
    for (final c in changes) {
      final effect = _Effect(
        kind: c.after == null ? OperationKind.delete : OperationKind.restore,
        path: c.path,
        restoreFromVersionId: c.after == null ? null : versionId,
        changes: [c],
      );
      last = _commit(effect);
      _undo.add(_StackEntry(last, effect));
    }
    _redo.clear();
    _emit('restore');
    return last;
  }

  // ---- compare -------------------------------------------------------------

  @override
  Future<VersionComparison> compare(String versionA, String versionB) async {
    _requireOpen();
    final a = _versionFiles[versionA];
    final b = _versionFiles[versionB];
    if (a == null || b == null) {
      throw CoreException(
        CoreErrorCode.notFound,
        'Version ${a == null ? versionA : versionB}',
      );
    }
    final paths = {...a.keys, ...b.keys}.toList()..sort();
    final removed = <String, String>{}; // path -> content
    final added = <String, String>{};
    final changes = <FileChange>[];
    for (final p in paths) {
      final x = a[p], y = b[p];
      if (x != null && y != null) {
        if (x == y) {
          changes.add(
            FileChange(
              path: p,
              status: FileStatus.unchanged,
              oldHash: _hashOf(x),
              newHash: _hashOf(y),
            ),
          );
        } else {
          changes.add(
            FileChange(
              path: p,
              status: FileStatus.modified,
              oldHash: _hashOf(x),
              newHash: _hashOf(y),
              hunks: diffLines(splitLines(x), splitLines(y)),
            ),
          );
        }
      } else if (x != null) {
        removed[p] = x;
      } else {
        added[p] = y!;
      }
    }
    // Pair identical-content removed/added files as renames.
    for (final entry in removed.entries.toList()) {
      final match = added.entries
          .where((e) => e.value == entry.value)
          .map((e) => e.key)
          .firstOrNull;
      if (match != null) {
        removed.remove(entry.key);
        added.remove(match);
        final h = _hashOf(entry.value);
        changes.add(
          FileChange(
            path: match,
            oldPath: entry.key,
            status: FileStatus.renamed,
            oldHash: h,
            newHash: h,
          ),
        );
      }
    }
    for (final e in removed.entries) {
      changes.add(
        FileChange(
          path: e.key,
          status: FileStatus.removed,
          oldHash: _hashOf(e.value),
          hunks: diffLines(splitLines(e.value), const []),
        ),
      );
    }
    for (final e in added.entries) {
      changes.add(
        FileChange(
          path: e.key,
          status: FileStatus.added,
          newHash: _hashOf(e.value),
          hunks: diffLines(const [], splitLines(e.value)),
        ),
      );
    }
    changes.sort((l, r) => l.path.compareTo(r.path));
    return VersionComparison(
      fromVersionId: versionA,
      toVersionId: versionB,
      commonAncestorId: _commonAncestor(versionA, versionB),
      files: changes,
    );
  }

  String? _commonAncestor(String a, String b) {
    final byId = {for (final v in _versions) v.id: v};
    final ancestorsOfA = <String>{};
    final stack = [a];
    while (stack.isNotEmpty) {
      final id = stack.removeLast();
      if (ancestorsOfA.add(id)) stack.addAll(byId[id]?.parentIds ?? const []);
    }
    final queue = [b];
    final seen = <String>{};
    while (queue.isNotEmpty) {
      final id = queue.removeAt(0);
      if (!seen.add(id)) continue;
      if (ancestorsOfA.contains(id)) return id;
      queue.addAll(byId[id]?.parentIds ?? const []);
    }
    return null;
  }

  // ---- snapshot ------------------------------------------------------------

  @override
  Future<SnapshotManifest> snapshot({
    CancelToken? cancel,
    ProgressCallback? onProgress,
  }) async {
    _requireOpen();
    final paths = _files.keys.toList()..sort();
    await _simulate(
      'scan',
      paths.length < 3 ? 3 : paths.length,
      cancel,
      onProgress,
    );
    final entries = <ManifestEntry>[];
    var total = 0;
    for (final p in paths) {
      final content = _files[p]!;
      final size = utf8.encode(content).length;
      total += size;
      final h = _hashOf(content);
      entries.add(
        ManifestEntry(
          path: p,
          size: size,
          hash: h,
          chunks: [ManifestChunk(hash: h, offset: 0, size: size)],
        ),
      );
    }
    await _simulate('hash', 2, cancel, onProgress);
    return SnapshotManifest(
      id: _uuid.v4(),
      workspaceId: _workspaceId,
      versionId: _head.isEmpty ? null : _head,
      createdAt: _clock(),
      entries: entries,
      totalSize: total,
      manifestHash: _hashOf(
        jsonEncode(entries.map((e) => e.toJson()).toList()),
      ),
    );
  }

  // ---- sync ----------------------------------------------------------------

  @override
  Future<List<QueuedOperation>> syncPending() async {
    _requireOpen();
    return [
      for (final q in _queue)
        if (q.state != QueueState.acked)
          QueuedOperation(operation: q.operation, attempts: 0, state: q.state),
    ];
  }

  @override
  Future<void> syncAck(List<String> operationIds) async {
    _requireOpen();
    final ids = operationIds.toSet();
    _queue.removeWhere((q) => ids.contains(q.operation.id));
    _emit('sync_ack');
  }

  @override
  Future<ImportResult> syncImport(List<Operation> operations) async {
    _requireOpen();
    var imported = 0, skipped = 0;
    final created = <Branch>[];
    for (final op in operations) {
      if (_operations.containsKey(op.id) ||
          _versionFiles.containsKey(op.versionId)) {
        skipped++;
        continue;
      }
      final parent = _versionFiles.containsKey(op.parentVersionId)
          ? op.parentVersionId!
          : _head;
      final parentFiles = _versionFiles[parent] ?? const <String, String>{};
      final parentVersion = _versions.where((v) => v.id == parent).firstOrNull;
      var idx = parentVersion == null
          ? -1
          : _branches.indexWhere(
              (b) =>
                  b.id == parentVersion.branchId &&
                  b.origin == BranchOrigin.conflict &&
                  b.headVersionId == parent,
            );
      if (idx < 0) {
        final shortDevice = op.deviceId.length >= 8
            ? op.deviceId.substring(0, 8)
            : op.deviceId;
        var n = 1;
        while (_branches.any((b) => b.name == 'conflict-$shortDevice-$n')) {
          n++;
        }
        _branches.add(
          Branch(
            id: _uuid.v4(),
            name: 'conflict-$shortDevice-$n',
            headVersionId: parent,
            baseVersionId: parent.isEmpty ? null : parent,
            origin: BranchOrigin.conflict,
            createdAt: _clock(),
          ),
        );
        idx = _branches.length - 1;
      }
      final branch = _branches[idx];
      _versions.add(
        Version(
          id: op.versionId,
          parentIds: parent.isEmpty ? const [] : [parent],
          branchId: branch.id,
          operationId: op.id,
          label: 'remote ${op.kind.name} ${op.path}',
          lamport: op.lamport,
          createdAt: op.createdAt,
        ),
      );
      _versionFiles[op.versionId] = parentFiles;
      _branches[idx] = branch.copyWith(headVersionId: op.versionId);
      _operations[op.id] = op;
      if (op.lamport > _lamport) _lamport = op.lamport;
      if (!created.any((b) => b.id == branch.id)) created.add(branch);
      imported++;
    }
    if (imported > 0) _emit('sync_import');
    return ImportResult(
      imported: imported,
      skipped: skipped,
      conflictBranches: [
        for (final b in created) _branches.firstWhere((x) => x.id == b.id),
      ],
    );
  }

  // ---- host-side conveniences ----------------------------------------------

  @override
  Future<List<WorkspaceFile>> listFiles() async {
    _requireOpen();
    final paths = _files.keys.toList()..sort();
    return [
      for (final p in paths)
        WorkspaceFile(path: p, size: utf8.encode(_files[p]!).length),
    ];
  }

  @override
  Future<String> readTextAt(String versionId, String path) async {
    _requireOpen();
    final snap = _versionFiles[versionId];
    if (snap == null) {
      throw CoreException(CoreErrorCode.notFound, 'Version $versionId');
    }
    final text = snap[path];
    if (text == null) {
      throw CoreException(CoreErrorCode.notFound, '$path not in version');
    }
    return text;
  }

  @override
  Future<Uint8List> readFile(String path) async {
    _requireOpen();
    final content = _files[_validPath(path)];
    if (content == null) {
      throw CoreException(CoreErrorCode.notFound, '$path not found');
    }
    return Uint8List.fromList(utf8.encode(content));
  }

  // ---- demo data -----------------------------------------------------------

  /// main: README, notes/todo.md, src/hello.txt, then an "experiment" branch
  /// off the third version with one commit, then three more commits on main
  /// (edit, edit, rename) and one undo, leaving undo=2, redo=1.
  Future<void> _seed() async {
    Future<void> run(OperationRequest r) async => execute(r);
    await run(
      OperationRequest.create(
        'README.md',
        '# Demo workspace\n\nWelcome to ChronoVault.\n',
      ),
    );
    await run(
      OperationRequest.create(
        'notes/todo.md',
        '# Todo\n\n- [ ] Write the plan\n- [ ] Review history\n',
      ),
    );
    await run(OperationRequest.create('src/hello.txt', 'hello\nworld\n'));
    final base = _head;
    final experiment = await createBranch('experiment');
    _currentBranch = experiment.id;
    await run(
      OperationRequest.edit(
        'notes/todo.md',
        '# Todo\n\n- [ ] Write the plan\n- [ ] Try the experiment\n',
      ),
    );
    // Back to main (no delay so open() stays quick).
    final snap = _versionFiles[base]!;
    _files = Map.of(snap);
    _head = base;
    _currentBranch = _branches.firstWhere((b) => b.name == 'main').id;
    _undo.clear();
    _redo.clear();
    await run(
      OperationRequest.edit(
        'README.md',
        '# Demo workspace\n\nWelcome to ChronoVault.\nEvery change is recorded.\n',
      ),
    );
    await run(
      OperationRequest.edit(
        'notes/todo.md',
        '# Todo\n\n- [x] Write the plan\n- [ ] Review history\n- [ ] Ship it\n',
      ),
    );
    await run(OperationRequest.rename('src/hello.txt', 'src/greeting.txt'));
    await undo();
  }
}
