import 'dart:async';
import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';
import 'package:path/path.dart' as p;

import '../contracts/contracts.dart';
import '../contracts/json_util.dart' show parseList, requireField;
import '../core_service.dart';
import '../text_at_version.dart';
import '../workspace_paths.dart';
import 'native_bindings.dart';

/// [CoreService] backed by the native ChronoVault core (`libchronovault`).
///
/// Every native call runs on one long-lived worker isolate, so the UI isolate
/// never blocks on disk or hashing work (`chronovault_c.h`: long-running calls
/// block the calling thread). The engine pointer only ever lives in that
/// isolate. Cancellation tokens are created and cancelled from the UI isolate
/// (`cv_cancel_token_cancel` is thread-safe) and passed to the worker by
/// address. Progress callbacks fire on the worker thread through an
/// isolate-local [NativeCallable] and are forwarded as messages.
class FfiCoreService
    implements EncryptedWorkspaceCore, DeltaSyncCore, CaptureCore {
  FfiCoreService({this.libraryPath});

  /// Explicit path to libchronovault (tests); null uses the code asset.
  final String? libraryPath;

  final StreamController<CoreEvent> _events = StreamController.broadcast();
  NativeBindings? _bindings;
  SendPort? _worker;
  Isolate? _isolate;
  ReceivePort? _fromWorker;
  Future<void>? _starting;
  int _nextId = 0;
  int _revision = 0;
  bool _open = false;
  bool _encrypted = false;

  @override
  bool get supportsEncryptedOpen => loadBindings().hasEncryptedOpen;
  @override
  bool get encryptedStore => _open && _encrypted;

  @override
  Future<({String workspaceId, bool encrypted})?> storedWorkspace(
    String stateDir,
  ) async {
    final config = File(p.join(stateDir, 'config.json'));
    if (!await config.exists()) return null;
    try {
      final data = jsonDecode(await config.readAsString()) as Json;
      if (data['format'] != 1 && data['format'] != 2) {
        throw const CoreException(CoreErrorCode.integrityFailure);
      }
      return (
        workspaceId: data['workspace_id'] as String,
        encrypted: data['format'] == 2,
      );
    } on Object {
      throw const CoreException(CoreErrorCode.integrityFailure);
    }
  }

  String? _workspaceRoot;
  String? _stateDir;
  final Map<int, Completer<_Reply>> _pending = {};
  final Map<int, ProgressCallback> _progress = {};

  @override
  bool get isOpen => _open;

  @override
  Stream<CoreEvent> get events => _events.stream;

  /// Loads the library in this isolate and checks the ABI version. A mismatch
  /// prevents opening a workspace with incompatible bindings.
  NativeBindings loadBindings() {
    final b = _bindings ??= NativeBindings(
      openNativeLibrary(explicitPath: libraryPath),
    );
    final abi = b.abiVersion();
    if (abi != kSupportedAbiVersion) {
      throw CoreException(
        CoreErrorCode.unsupported,
        'libchronovault ABI $abi, app expects $kSupportedAbiVersion',
      );
    }
    return b;
  }

  Future<void> _ensureWorker() => _starting ??= _startWorker();

  Future<void> _startWorker() async {
    loadBindings();
    final port = ReceivePort();
    _fromWorker = port;
    final ready = Completer<SendPort>();
    port.listen((message) {
      if (message is SendPort) {
        ready.complete(message);
        return;
      }
      final m = message as List<Object?>;
      if (m[0] == 'init_error') {
        if (!ready.isCompleted) {
          ready.completeError(
            CoreException(CoreErrorCode.unsupported, m[1] as String),
          );
        }
        return;
      }
      final id = m[0] as int;
      if (m[1] == 'progress') {
        final event = ProgressEvent(
          phase: m[2] as String,
          done: m[3] as int,
          total: m[4] as int,
        );
        _progress[id]?.call(event);
        if (!_events.isClosed) _events.add(CoreProgress(event));
        return;
      }
      _pending.remove(id)?.complete(_Reply(m[2] as int, m[3] as String?));
    });
    _isolate = await Isolate.spawn(_workerMain, [
      port.sendPort,
      libraryPath,
    ], debugName: 'chronovault-core');
    _worker = await ready.future;
  }

  Future<String> _call(
    String method,
    List<Object?> args, {
    ProgressCallback? onProgress,
  }) async {
    await _ensureWorker();
    final id = _nextId++;
    final done = Completer<_Reply>();
    _pending[id] = done;
    if (onProgress != null) _progress[id] = onProgress;
    _worker!.send([id, method, ...args]);
    final reply = await done.future;
    _progress.remove(id);
    if (reply.status != 0) throw _errorFrom(reply);
    return reply.json ?? '{}';
  }

  Future<Json> _callJson(
    String method,
    List<Object?> args, {
    ProgressCallback? onProgress,
  }) async =>
      jsonDecode(await _call(method, args, onProgress: onProgress)) as Json;

  static CoreException _errorFrom(_Reply r) {
    final raw = r.json;
    if (raw != null && raw.isNotEmpty) {
      try {
        return CoreException.fromJson(jsonDecode(raw) as Json);
      } on Object {
        return CoreException.fromStatus(r.status, raw);
      }
    }
    return CoreException.fromStatus(r.status);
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
    if (!_events.isClosed) _events.add(CoreStateChanged(++_revision, reason));
  }

  /// Runs [body] with a native cancel token mirroring [cancel].
  Future<T> _withCancel<T>(
    CancelToken? cancel,
    Future<T> Function(int tokenAddress) body,
  ) async {
    if (cancel == null) return body(0);
    cancel.throwIfCancelled();
    final b = loadBindings();
    final token = b.cancelTokenNew();
    var freed = false;
    unawaited(
      cancel.whenCancelled.then((_) {
        if (!freed) b.cancelTokenCancel(token);
      }),
    );
    try {
      return await body(token.address);
    } finally {
      freed = true;
      b.cancelTokenFree(token);
    }
  }

  // ---- lifecycle -------------------------------------------------------------

  @override
  Future<WorkspaceInfo> open({
    required String workspaceRoot,
    required String stateDir,
    required String deviceId,
    String? workspaceId,
  }) => _openWorkspace(workspaceRoot, stateDir, deviceId, workspaceId, null);

  @override
  Future<WorkspaceInfo> openEncrypted({
    required String workspaceRoot,
    required String stateDir,
    required String deviceId,
    required String workspaceId,
    required Uint8List key,
  }) {
    if (!supportsEncryptedOpen) {
      throw const CoreException(CoreErrorCode.unsupported);
    }
    if (key.length != 32) {
      throw const CoreException(CoreErrorCode.invalidArgument);
    }
    return _openWorkspace(workspaceRoot, stateDir, deviceId, workspaceId, key);
  }

  Future<WorkspaceInfo> _openWorkspace(
    String workspaceRoot,
    String stateDir,
    String deviceId,
    String? workspaceId,
    Uint8List? key,
  ) async {
    if (_open) await close();
    final info = WorkspaceInfo.fromJson(
      await _callJson('open', [
        workspaceRoot,
        stateDir,
        deviceId,
        workspaceId,
        key,
      ]),
    );
    _lastCaptured = 0;
    _open = true;
    _encrypted = key != null;
    _workspaceRoot = info.workspaceRoot;
    _stateDir = info.stateDir;
    _emit('open');
    return info;
  }

  @override
  Future<void> close() async {
    if (!_open) return;
    _open = false;
    await _call('close', const []);
  }

  @override
  Future<void> dispose() async {
    try {
      await close();
    } on Object {
      // Best effort on shutdown.
    }
    _isolate?.kill(priority: Isolate.beforeNextEvent);
    _fromWorker?.close();
    for (final c in _pending.values) {
      // Complete with a terminal reply instead of completing the future with
      // an error. A provider can be disposing at the same time as an in-flight
      // call, and an unobserved completeError would surface as an uncaught
      // asynchronous exception during shutdown. Callers that are still
      // awaiting the reply receive the same CoreException from _errorFrom.
      c.complete(_Reply(CoreErrorCode.invalidState.code, 'Core disposed'));
    }
    _pending.clear();
    await _events.close();
  }

  @override
  Future<WorkspaceInfo> workspaceInfo() async {
    _requireOpen();
    return WorkspaceInfo.fromJson(await _callJson('info', const []));
  }

  @override
  Future<VerifyResult> verify() async {
    _requireOpen();
    return VerifyResult.fromJson(await _callJson('verify', const []));
  }

  // ---- operations ----------------------------------------------------------

  @override
  Future<OperationResult> execute(OperationRequest request) async {
    _requireOpen();
    final r = OperationResult.fromJson(
      await _callJson('execute', [jsonEncode(request.toJson())]),
    );
    _emit('execute');
    return r;
  }

  @override
  Future<OperationResult> undo() async {
    _requireOpen();
    final r = OperationResult.fromJson(await _callJson('undo', const []));
    _emit('undo');
    return r;
  }

  @override
  Future<OperationResult> redo() async {
    _requireOpen();
    final r = OperationResult.fromJson(await _callJson('redo', const []));
    _emit('redo');
    return r;
  }

  @override
  Future<StackState> stackState() async {
    _requireOpen();
    return StackState.fromJson(await _callJson('stacks', const []));
  }

  // ---- graph -----------------------------------------------------------------

  @override
  Future<HistorySnapshot> history() async {
    _requireOpen();
    return HistorySnapshot.fromJson(await _callJson('history', const []));
  }

  @override
  Future<Branch> createBranch(String name, {String? fromVersionId}) async {
    _requireOpen();
    final b = Branch.fromJson(await _callJson('branch', [name, fromVersionId]));
    _emit('branch');
    return b;
  }

  @override
  Future<String> checkout(
    String versionId, {
    CancelToken? cancel,
    ProgressCallback? onProgress,
  }) async {
    _requireOpen();
    final json = await _withCancel(
      cancel,
      (token) =>
          _callJson('checkout', [versionId, token], onProgress: onProgress),
    );
    _emit('checkout');
    return requireField<String>(json, 'head');
  }

  @override
  Future<VersionComparison> compare(String versionA, String versionB) async {
    _requireOpen();
    return VersionComparison.fromJson(
      await _callJson('compare', [versionA, versionB]),
    );
  }

  @override
  Future<Operation> restore(
    String versionId, {
    String? path,
    CancelToken? cancel,
    ProgressCallback? onProgress,
  }) async {
    _requireOpen();
    final json = await _withCancel(
      cancel,
      (token) => _callJson('restore', [
        versionId,
        path,
        token,
      ], onProgress: onProgress),
    );
    _emit('restore');
    return Operation.fromJson(requireField<Json>(json, 'operation'));
  }

  @override
  Future<SnapshotManifest> snapshot({
    CancelToken? cancel,
    ProgressCallback? onProgress,
  }) async {
    _requireOpen();
    final json = await _withCancel(
      cancel,
      (token) => _callJson('snapshot', [token], onProgress: onProgress),
    );
    _emit('snapshot');
    return SnapshotManifest.fromJson(json);
  }

  // ---- sync ------------------------------------------------------------------

  Future<Json> _encryptedBlob(String method, List<Object?> args) async {
    if (!encryptedStore) throw const CoreException(CoreErrorCode.cryptoError);
    final result = await _callJson(method, args);
    if (!(result['key_id'] as String).startsWith('cvb1:')) {
      throw const CoreException(CoreErrorCode.cryptoError);
    }
    return result;
  }

  @override
  Future<({String address, String keyId, bool present})> blobInfo(
    String hash,
  ) async {
    final result = await _encryptedBlob('blob_info', [hash]);
    return (
      address: result['address'] as String,
      keyId: result['key_id'] as String,
      present: result['present'] as bool,
    );
  }

  @override
  Future<Uint8List> exportBlob(String hash) async {
    final result = await _encryptedBlob('blob_export', [hash]);
    return base64Decode(result['blob_base64'] as String);
  }

  @override
  Future<void> importBlob(String hash, Uint8List ciphertext) async {
    await _encryptedBlob('blob_import', [hash, base64Encode(ciphertext)]);
  }

  @override
  Future<SyncPendingBatch> syncPendingWithStats() async {
    _requireOpen();
    final json = await _callJson('sync_pending', const []);
    return SyncPendingBatch(
      parseList(json['pending'], QueuedOperation.fromJson, 'pending'),
      DeltaStats.fromResult(json),
    );
  }

  @override
  Future<List<QueuedOperation>> syncPending() async =>
      (await syncPendingWithStats()).operations;

  @override
  Future<DeltaStats> syncAckWithReceipts(
    List<String> ids,
    Set<String> uploadedHashes,
  ) async {
    _requireOpen();
    if (ids.isEmpty) return const DeltaStats();
    final result = await _callJson('sync_ack', [
      jsonEncode({'ids': ids, 'uploaded_hashes': uploadedHashes.toList()}),
    ]);
    _emit('sync_ack');
    return DeltaStats.fromResult(result) ?? const DeltaStats();
  }

  @override
  Future<void> syncAck(List<String> operationIds) async {
    _requireOpen();
    if (operationIds.isEmpty) return;
    await _call('sync_ack', [jsonEncode(operationIds)]);
    _emit('sync_ack');
  }

  @override
  Future<ImportResult> syncImport(List<Operation> operations) async {
    _requireOpen();
    final r = ImportResult.fromJson(
      await _callJson('sync_import', [
        jsonEncode([for (final o in operations) o.toJson()]),
      ]),
    );
    _emit('sync_import');
    return r;
  }

  int _lastCaptured = 0;

  @override
  bool get supportsCapture => loadBindings().hasCapture;

  Future<CaptureStatus> _capture(
    String action, [
    CaptureOptions? options,
  ]) async {
    _requireOpen();
    if (!supportsCapture) throw const CoreException(CoreErrorCode.unsupported);
    final json = await _callJson(action, [
      if (options != null) jsonEncode(options.toJson()),
    ]);
    final result = CaptureStatus.fromJson(json);
    if (options != null) _lastCaptured = 0;
    if (_open && result.captured > _lastCaptured) _emit('capture');
    _lastCaptured = result.captured;
    return result;
  }

  @override
  Future<CaptureStatus> captureStart(CaptureOptions options) =>
      _capture('capture_start', options);
  @override
  Future<CaptureStatus> captureStatus() => _capture('capture_status');
  @override
  Future<CaptureStatus> capturePause() => _capture('capture_pause');
  @override
  Future<CaptureStatus> captureResume() => _capture('capture_resume');
  @override
  Future<CaptureStatus> captureStop() => _capture('capture_stop');

  // ---- host-side file access -------------------------------------------------

  @override
  Future<List<WorkspaceFile>> listFiles() async {
    _requireOpen();
    return listWorkspaceFiles(_workspaceRoot!, stateDir: _stateDir);
  }

  @override
  Future<Uint8List> readFile(String path) async {
    _requireOpen();
    final file = File(resolveWorkspacePath(_workspaceRoot!, path));
    if (!await file.exists()) {
      throw CoreException(CoreErrorCode.notFound, '$path not found');
    }
    try {
      return await file.readAsBytes();
    } on FileSystemException catch (e) {
      throw CoreException(CoreErrorCode.ioError, e.message);
    }
  }

  @override
  Future<String> readTextAt(String versionId, String path) async {
    _requireOpen();
    final root = (await workspaceInfo()).rootVersionId;
    if (versionId == root) {
      throw CoreException(CoreErrorCode.notFound, '$path not in version');
    }
    final cmp = await compare(root, versionId);
    for (final f in cmp.files) {
      if (f.path == path && f.status != FileStatus.removed) {
        return textFromAddedFile(f);
      }
    }
    throw CoreException(CoreErrorCode.notFound, '$path not in version');
  }
}

class _Reply {
  const _Reply(this.status, this.json);
  final int status;
  final String? json;
}

// ---- worker isolate -----------------------------------------------------------

void _workerMain(List<Object?> init) {
  final reply = init[0] as SendPort;
  final libPath = init[1] as String?;
  late final NativeBindings b;
  try {
    b = NativeBindings(openNativeLibrary(explicitPath: libPath));
  } on Object catch (e) {
    reply.send(['init_error', '$e']);
    return;
  }
  final port = ReceivePort();
  reply.send(port.sendPort);
  var engine = nullptr.cast<CvEngine>();

  port.listen((message) {
    final m = message as List<Object?>;
    final id = m[0] as int;
    final method = m[1] as String;
    final args = m.sublist(2);
    final out = calloc<Pointer<Utf8>>();
    final arena = Arena();
    NativeCallable<CvProgressNative>? progress;
    Pointer<Utf8> str(Object? v) =>
        v == null ? nullptr : (v as String).toNativeUtf8(allocator: arena);
    Pointer<CvCancelToken> token(Object? v) =>
        Pointer<CvCancelToken>.fromAddress((v as int?) ?? 0);
    Pointer<NativeFunction<CvProgressNative>> progressFn() {
      progress = NativeCallable<CvProgressNative>.isolateLocal((
        Pointer<Void> _,
        Pointer<Utf8> phase,
        int done,
        int total,
      ) {
        reply.send([id, 'progress', phase.toDartString(), done, total]);
      });
      return progress!.nativeFunction;
    }

    var status = 0;
    try {
      if (method != 'open' && engine == nullptr) {
        status = CoreErrorCode.invalidState.code;
        reply.send([
          id,
          'done',
          status,
          jsonEncode(
            const CoreException(
              CoreErrorCode.invalidState,
              'Engine is not open',
            ).toJson(),
          ),
        ]);
        return;
      }
      switch (method) {
        case 'open':
          if (engine != nullptr) {
            b.engineClose(engine);
            engine = nullptr;
          }
          final pe = arena<Pointer<CvEngine>>();
          final wsId = args[3] as String?;
          final key = args[4] as Uint8List?;
          if (key == null) {
            status = b.engineOpenWorkspace(
              str(args[0]),
              str(args[1]),
              str(args[2]),
              (wsId == null || wsId.isEmpty) ? nullptr : str(wsId),
              pe,
              out,
            );
          } else {
            final ptr = arena<Uint8>(key.length);
            final native = ptr.asTypedList(key.length);
            try {
              native.setAll(0, key);
              status = b.engineOpenEncrypted(
                str(args[0]),
                str(args[1]),
                str(args[2]),
                str(wsId),
                ptr,
                key.length,
                pe,
                out,
              );
            } finally {
              native.fillRange(0, native.length, 0);
              key.fillRange(0, key.length, 0);
            }
          }
          if (status == 0) engine = pe.value;
        case 'close':
          b.engineClose(engine);
          engine = nullptr;
        case 'info':
          status = b.workspaceInfo(engine, out);
        case 'verify':
          status = b.verify(engine, out);
        case 'execute':
          status = b.execute(engine, str(args[0]), out);
        case 'undo':
          status = b.undo(engine, out);
        case 'redo':
          status = b.redo(engine, out);
        case 'stacks':
          status = b.stackState(engine, out);
        case 'history':
          status = b.history(engine, out);
        case 'branch':
          status = b.branchCreate(engine, str(args[0]), str(args[1]), out);
        case 'compare':
          status = b.compare(engine, str(args[0]), str(args[1]), out);
        case 'checkout':
          status = b.checkout(
            engine,
            str(args[0]),
            token(args[1]),
            progressFn(),
            nullptr,
            out,
          );
        case 'restore':
          status = b.restore(
            engine,
            str(args[0]),
            str(args[1]),
            token(args[2]),
            progressFn(),
            nullptr,
            out,
          );
        case 'snapshot':
          status = b.snapshot(
            engine,
            token(args[0]),
            progressFn(),
            nullptr,
            out,
          );
        case 'blob_info':
          status = b.blobInfo(engine, str(args[0]), out);
        case 'blob_export':
          status = b.blobExport(engine, str(args[0]), out);
        case 'blob_import':
          status = b.blobImport(engine, str(args[0]), str(args[1]), out);
        case 'capture_start':
          status = b.captureStart(engine, str(args[0]), out);
        case 'capture_status':
          status = b.captureStatus(engine, out);
        case 'capture_pause':
          status = b.capturePause(engine, out);
        case 'capture_resume':
          status = b.captureResume(engine, out);
        case 'capture_stop':
          status = b.captureStop(engine, out);
        case 'sync_pending':
          status = b.syncPending(engine, out);
        case 'sync_ack':
          status = b.syncAck(engine, str(args[0]), out);
        case 'sync_import':
          status = b.syncImport(engine, str(args[0]), out);
        default:
          status = CoreErrorCode.unsupported.code;
      }
      String? json;
      if (out.value != nullptr) {
        json = out.value.toDartString();
        b.stringFree(out.value);
      }
      reply.send([id, 'done', status, json]);
    } on Object catch (e) {
      reply.send([
        id,
        'done',
        CoreErrorCode.internal.code,
        jsonEncode(
          CoreException(
            CoreErrorCode.internal,
            method == 'open' ? 'Workspace open failed' : '$e',
          ).toJson(),
        ),
      ]);
    } finally {
      progress?.close();
      arena.releaseAll();
      calloc.free(out);
    }
  });
}
