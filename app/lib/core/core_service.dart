import 'dart:typed_data';

import 'cancel_token.dart';
import 'contracts/contracts.dart';

export 'cancel_token.dart';

/// Progress callback for long operations (`cv_progress_fn`).
typedef ProgressCallback = void Function(ProgressEvent event);

/// Events published on [CoreService.events].
sealed class CoreEvent {
  const CoreEvent();
}

/// Emitted after any state mutation (execute/undo/redo/checkout/branch/
/// restore/sync import). Providers refetch history and stacks on it.
/// [revision] increases monotonically so identical reasons still differ.
class CoreStateChanged extends CoreEvent {
  const CoreStateChanged(this.revision, this.reason);
  final int revision;

  /// Short tag, e.g. "execute", "undo", "redo", "checkout", "branch".
  final String reason;

  @override
  String toString() => 'CoreStateChanged($revision, $reason)';
}

/// Mirrors a native progress callback of a long-running operation.
class CoreProgress extends CoreEvent {
  const CoreProgress(this.event);
  final ProgressEvent event;
}

/// A file in the workspace (host-side convenience, not part of the C ABI).
class WorkspaceFile {
  const WorkspaceFile({required this.path, required this.size});
  final String path;
  final int size;
}

/// The only way Flutter code talks to the ChronoVault core.
///
/// Mirrors `core/include/chronovault/chronovault_c.h` one-to-one, but async and
/// Dart-typed. Every method throws [CoreException] on failure (the Dart form of
/// a non-zero `cv_status` / `{"error":{...}}` result). Implementations:
/// `MockCoreService` (in-memory, default) and, in CV-11, an FFI adapter that
/// runs native calls off the UI isolate.
///
/// Feature code must depend on this interface (via `coreServiceProvider`) and
/// never on dart:ffi.
abstract class CoreService {
  /// Whether [open] succeeded and [close] has not been called.
  bool get isOpen;

  /// State-change and progress notifications. Broadcast stream.
  Stream<CoreEvent> get events;

  /// `cv_engine_open_workspace`. [workspaceRoot] is the user-selected
  /// directory, [stateDir] the app-private directory for history/blobs/sync
  /// queue and [deviceId] the UUID persisted by the host. [workspaceId] binds
  /// the state dir to a shared workspace (every device of a cloud workspace
  /// opens with the same id so their histories share one root); null reuses
  /// the stored id or creates one for a new state dir.
  Future<WorkspaceInfo> open({
    required String workspaceRoot,
    required String stateDir,
    required String deviceId,
    String? workspaceId,
  });

  /// `cv_workspace_info`.
  Future<WorkspaceInfo> workspaceInfo();

  /// `cv_verify` (CV-14): re-checks the tamper-evident hash chain. A broken
  /// chain throws [CoreException] with [CoreErrorCode.integrityFailure].
  Future<VerifyResult> verify();

  /// `cv_engine_close`. Safe to call when already closed.
  Future<void> close();

  /// Closes the engine and releases the event stream and any worker.
  Future<void> dispose();

  /// `cv_execute`.
  Future<OperationResult> execute(OperationRequest request);

  /// `cv_undo`. The returned operation is the recorded inverse; its
  /// `revertsOperationId` names the operation that was undone.
  Future<OperationResult> undo();

  /// `cv_redo`. Analogous to [undo].
  Future<OperationResult> redo();

  /// `cv_stack_state`.
  Future<StackState> stackState();

  /// `cv_history`.
  Future<HistorySnapshot> history();

  /// `cv_branch_create`. [fromVersionId] null means head. Does NOT switch to
  /// the new branch: call [checkout] with its head afterwards.
  Future<Branch> createBranch(String name, {String? fromVersionId});

  /// `cv_checkout`. Returns the new head version id. Throws
  /// [CoreErrorCode.conflict] instead of overwriting unrecorded local edits.
  Future<String> checkout(
    String versionId, {
    CancelToken? cancel,
    ProgressCallback? onProgress,
  });

  /// `cv_compare`.
  Future<VersionComparison> compare(String versionA, String versionB);

  /// `cv_restore`. [path] null restores the whole workspace. Every changed
  /// file becomes its own operation (`restore`, or `delete` when the file is
  /// absent in that version); the last one is returned. Nothing to change
  /// throws [CoreErrorCode.invalidState].
  Future<Operation> restore(
    String versionId, {
    String? path,
    CancelToken? cancel,
    ProgressCallback? onProgress,
  });

  /// `cv_snapshot`.
  Future<SnapshotManifest> snapshot({
    CancelToken? cancel,
    ProgressCallback? onProgress,
  });

  /// `cv_sync_pending`.
  Future<List<QueuedOperation>> syncPending();

  /// `cv_sync_ack`.
  Future<void> syncAck(List<String> operationIds);

  /// `cv_sync_import`.
  Future<ImportResult> syncImport(List<Operation> operations);

  // --- Host-side conveniences (NOT in the C ABI) ---------------------------
  // The workspace browser and editor need file contents/listing. The real
  // adapter implements these with dart:io under the workspace root, validating
  // every path with the same rules as the core (relative, no "..").

  /// Lists files in the working tree (workspace-relative POSIX paths, sorted).
  Future<List<WorkspaceFile>> listFiles();

  /// Reads the current working-tree content of [path].
  Future<Uint8List> readFile(String path);

  /// Text content of [path] as it was in [versionId] (time-travel scrubber,
  /// CV-19). Built on `cv_compare` against the root version, so it needs no
  /// extra ABI. Throws `not_found` when the file is absent in that version and
  /// `unsupported` for binary or unavailable content.
  Future<String> readTextAt(String versionId, String path);
}

/// Optional ABI v1 capabilities. Older libraries and mock cores continue to
/// use the app's CVB1 adapter. Only encrypted stores can transfer raw objects.
abstract interface class EncryptedWorkspaceCore implements CoreService {
  bool get supportsEncryptedOpen;
  bool get encryptedStore;

  /// Borrow [key] only until the returned future completes.
  Future<WorkspaceInfo> openEncrypted({
    required String workspaceRoot,
    required String stateDir,
    required String deviceId,
    required String workspaceId,
    required Uint8List key,
  });

  /// Read the existing configuration without opening or changing its mode.
  Future<({String workspaceId, bool encrypted})?> storedWorkspace(
    String stateDir,
  );

  Future<({String address, String keyId, bool present})> blobInfo(String hash);
  Future<Uint8List> exportBlob(String hash);
  Future<void> importBlob(String hash, Uint8List ciphertext);
}

/// Additive sync capability. Keep the original array-based calls for older
/// libraries and clients that cannot provide storage receipts.
abstract interface class DeltaSyncCore implements CoreService {
  Future<SyncPendingBatch> syncPendingWithStats();
  Future<DeltaStats> syncAckWithReceipts(
    List<String> ids,
    Set<String> uploadedHashes,
  );
}

/// The core owns one watcher per open workspace and joins it on close.
abstract interface class CaptureCore implements CoreService {
  bool get supportsCapture;
  Future<CaptureStatus> captureStart(CaptureOptions options);
  Future<CaptureStatus> captureStatus();
  Future<CaptureStatus> capturePause();
  Future<CaptureStatus> captureResume();
  Future<CaptureStatus> captureStop();
}
