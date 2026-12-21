import 'dart:async';
import 'dart:io' show Platform;

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../app/providers.dart';
import '../core/contracts/contracts.dart';
import '../core/core_service.dart';
import '../security/workspace_key.dart';
import 'encrypted_operations.dart';
import 'cloud_models.dart';
import 'cloud_repository.dart';
import 'sync_engine.dart';

/// The cloud backend, or null when the cloud is disabled/unconfigured.
/// `main()` overrides it with [SupabaseCloudRepository]; tests use the fake.
final cloudRepositoryProvider = Provider<CloudRepository?>((ref) => null);

/// The signed-in user (null when signed out or the cloud is off).
final cloudUserProvider = StreamProvider<CloudUser?>((ref) {
  final repo = ref.watch(cloudRepositoryProvider);
  if (repo == null) return Stream.value(null);
  final controller = StreamController<CloudUser?>();
  controller.add(repo.currentUser);
  final sub = repo.userChanges.listen(controller.add);
  ref.onDispose(() {
    sub.cancel();
    controller.close();
  });
  return controller.stream;
});

/// Cloud workspace id linked to the open local workspace, or null.
class LinkedWorkspaceController extends Notifier<String?> {
  @override
  String? build() {
    final root = ref.watch(workspaceRootProvider);
    return root == null
        ? null
        : ref.watch(preferencesProvider).linkedWorkspaceId(root);
  }

  Future<void> set(String? workspaceId) async {
    final root = ref.read(workspaceRootProvider);
    if (root == null) return;
    await ref.read(preferencesProvider).setLinkedWorkspaceId(root, workspaceId);
    state = workspaceId;
  }
}

final linkedWorkspaceProvider =
    NotifierProvider<LinkedWorkspaceController, String?>(
      LinkedWorkspaceController.new,
    );

/// Workspaces the user is a member of.
final cloudWorkspacesProvider =
    FutureProvider.autoDispose<List<CloudWorkspace>>((ref) async {
      final repo = ref.watch(cloudRepositoryProvider);
      final user = await ref.watch(cloudUserProvider.future);
      if (repo == null || user == null) return const [];
      return repo.listWorkspaces();
    });

final cloudMembersProvider = FutureProvider.autoDispose
    .family<List<CloudMember>, String>((ref, ws) async {
      final repo = ref.watch(cloudRepositoryProvider);
      if (repo == null) return const [];
      return repo.listMembers(ws);
    });

/// Online/offline from the OS (connectivity_plus). Optimistically true where
/// the plugin is unavailable (tests).
final onlineProvider = StreamProvider<bool>((ref) async* {
  final connectivity = Connectivity();
  try {
    final now = await connectivity.checkConnectivity();
    yield !now.contains(ConnectivityResult.none) || now.length > 1;
    yield* connectivity.onConnectivityChanged.map(
      (r) => !r.contains(ConnectivityResult.none) || r.length > 1,
    );
  } on Object {
    yield true;
  }
});

class SyncPrefsCursorStore implements SyncCursorStore {
  SyncPrefsCursorStore(this.ref);
  final Ref ref;
  @override
  int pullCursor(String workspaceId) =>
      ref.read(preferencesProvider).pullCursor(workspaceId);
  @override
  Future<void> setPullCursor(String workspaceId, int seq) =>
      ref.read(preferencesProvider).setPullCursor(workspaceId, seq);
}

/// Override this factory to use an ABI-backed implementation or a test cipher.
final workspaceCipherFactoryProvider =
    Provider<WorkspaceCipher Function(WorkspaceKey)>(
      (ref) => AeadWorkspaceCipher.new,
    );

enum WorkspaceKeyPhase { setup, locked, needsRecovery, unlocked }

/// Only the phase is exposed to listeners. Sessions expire on sign-out,
/// workspace changes, unlinking, or an explicit lock.
class WorkspaceKeyController extends Notifier<WorkspaceKeyPhase> {
  WorkspaceKey? _key;
  WorkspaceKeyStore? _store;
  int _session = 0;

  @override
  WorkspaceKeyPhase build() {
    final member = ref.watch(cloudUserProvider.select((u) => u.value?.id));
    final workspace = ref.watch(linkedWorkspaceProvider);
    ref.watch(workspaceRootProvider);
    final storage = ref.watch(secureStoreProvider);
    ref.onDispose(() {
      _session++;
      _key = null;
    });
    _store = member == null || workspace == null
        ? null
        : WorkspaceKeyStore(storage, member, workspace);
    return _store == null ? WorkspaceKeyPhase.setup : WorkspaceKeyPhase.locked;
  }

  WorkspaceKey get unlockedKey =>
      _key ?? (throw const CoreException(CoreErrorCode.cryptoError));
  KeyMetadata get metadata => unlockedKey.metadata;
  WorkspaceCipher get cipher =>
      ref.read(workspaceCipherFactoryProvider)(unlockedKey);
  String exportRecovery() => unlockedKey.exportRecovery();

  void lock() {
    _session++;
    _key = null;
    state = WorkspaceKeyPhase.locked;
  }

  Future<void> unlock() async {
    final session = ++_session;
    final key = await _store!.read();
    if (_session != session) return;
    _key = key;
    state = key == null
        ? WorkspaceKeyPhase.needsRecovery
        : WorkspaceKeyPhase.unlocked;
  }

  Future<void> importRecovery(String code) async {
    final session = ++_session;
    final store = _store!;
    final createCipher = ref.read(workspaceCipherFactoryProvider);
    final key = await WorkspaceKey.recover(store.workspaceId, code);
    // Verify the candidate against existing encrypted history before saving.
    final repo = ref.read(cloudRepositoryProvider)!;
    final first = await repo.pullOperations(
      store.workspaceId,
      sinceSeq: 0,
      limit: 1,
    );
    if (first.operations.isNotEmpty) {
      await EncryptedOperations(createCipher(key)).open(first.operations.first);
    }
    if (_session != session) return;
    final saved = await store.save(key);
    if (_session != session) return;
    _key = saved;
    state = WorkspaceKeyPhase.unlocked;
  }
}

final workspaceKeyProvider =
    NotifierProvider<WorkspaceKeyController, WorkspaceKeyPhase>(
      WorkspaceKeyController.new,
    );

enum SyncPhase {
  disabled,
  signedOut,
  notLinked,
  locked,
  idle,
  syncing,
  offline,
  error,
}

class SyncState {
  const SyncState({
    required this.phase,
    this.pending = 0,
    this.lastSyncAt,
    this.lastReport,
    this.message,
    this.nextRetryAt,
    this.totalDelta = const DeltaStats(),
    this.totalUploadedBytes = 0,
    this.totalDownloadedBytes = 0,
    this.unreadConflicts = const [],
  });

  final SyncPhase phase;
  final int pending;
  final DateTime? lastSyncAt;
  final SyncReport? lastReport;
  final String? message;
  final DateTime? nextRetryAt;
  final DeltaStats totalDelta;
  final int totalUploadedBytes;
  final int totalDownloadedBytes;

  /// Conflict branches created by sync that the user has not looked at.
  final List<Branch> unreadConflicts;

  SyncState copyWith({
    SyncPhase? phase,
    int? pending,
    DateTime? lastSyncAt,
    SyncReport? lastReport,
    String? message,
    bool clearMessage = false,
    DateTime? nextRetryAt,
    bool clearRetry = false,
    DeltaStats? totalDelta,
    int? totalUploadedBytes,
    int? totalDownloadedBytes,
    List<Branch>? unreadConflicts,
  }) => SyncState(
    phase: phase ?? this.phase,
    pending: pending ?? this.pending,
    lastSyncAt: lastSyncAt ?? this.lastSyncAt,
    lastReport: lastReport ?? this.lastReport,
    message: clearMessage ? null : (message ?? this.message),
    nextRetryAt: clearRetry ? null : (nextRetryAt ?? this.nextRetryAt),
    totalDelta: totalDelta ?? this.totalDelta,
    totalUploadedBytes: totalUploadedBytes ?? this.totalUploadedBytes,
    totalDownloadedBytes: totalDownloadedBytes ?? this.totalDownloadedBytes,
    unreadConflicts: unreadConflicts ?? this.unreadConflicts,
  );
}

String devicePlatform() {
  if (kIsWeb) return 'web';
  if (Platform.isMacOS) return 'macos';
  if (Platform.isWindows) return 'windows';
  if (Platform.isIOS) return 'ios';
  if (Platform.isAndroid) return 'android';
  if (Platform.isLinux) return 'linux';
  return 'other';
}

String deviceName() {
  if (kIsWeb) return 'Web browser';
  try {
    final host = Platform.localHostname;
    if (host.isNotEmpty) {
      return host.length > 100 ? host.substring(0, 100) : host;
    }
  } on Object {
    // Fall through.
  }
  return devicePlatform();
}

/// Drives background sync (CV-10): debounced after local changes, on realtime
/// notifications from other devices, on reconnect, and on retry with
/// exponential backoff (5 s doubling to 5 min) after failures.
class SyncController extends Notifier<SyncState> {
  Timer? _debounce;
  Timer? _retry;
  StreamSubscription<void>? _realtime;
  int _failures = 0;
  CancelToken? _active;
  bool _linking = false;
  bool _again = false;
  final Set<String> _registeredDevices = {};

  CloudRepository? get _repo => ref.read(cloudRepositoryProvider);

  @override
  SyncState build() {
    final repo = ref.watch(cloudRepositoryProvider);
    final user = ref.watch(cloudUserProvider.select((u) => u.value?.id));
    final ws = ref.watch(linkedWorkspaceProvider);
    final keyPhase = ref.watch(workspaceKeyProvider);
    ref.onDispose(() {
      _active?.cancel();
      _active = null;
      _again = false;
      _debounce?.cancel();
      _retry?.cancel();
      _realtime?.cancel();
    });
    if (repo == null) return const SyncState(phase: SyncPhase.disabled);
    if (user == null) return const SyncState(phase: SyncPhase.signedOut);
    if (ws == null) return const SyncState(phase: SyncPhase.notLinked);

    if (keyPhase != WorkspaceKeyPhase.unlocked) {
      return const SyncState(phase: SyncPhase.locked);
    }

    // Local changes -> debounced sync.
    ref.listen(coreStateChangesProvider, (_, next) {
      final reason = next.value?.reason;
      if (reason == null || reason == 'sync_ack' || reason == 'sync_import') {
        return;
      }
      _refreshPending();
      if (ref.read(preferencesProvider).autoSync) _schedule();
    });
    // Back online -> sync.
    ref.listen(onlineProvider, (prev, next) {
      if (next.value == true && prev?.value == false) {
        _schedule(immediate: true);
      }
      if (next.value == false) {
        state = state.copyWith(
          phase: SyncPhase.offline,
          message: "You're offline. Changes are kept and will sync later.",
        );
      }
    });
    // Other devices -> sync.
    _realtime = repo.remoteChanges(ws).listen((_) {
      if (ref.read(preferencesProvider).autoSync) _schedule();
    });
    Future.microtask(() {
      _refreshPending();
      if (ref.read(preferencesProvider).autoSync) _schedule(immediate: true);
    });
    return const SyncState(phase: SyncPhase.idle);
  }

  Future<void> _refreshPending() async {
    try {
      final core = ref.read(coreServiceProvider);
      if (!core.isOpen) return;
      final n = (await core.workspaceInfo()).pendingCount;
      if (n != state.pending) state = state.copyWith(pending: n);
    } on Object {
      // Not open yet.
    }
  }

  void _schedule({bool immediate = false}) {
    _debounce?.cancel();
    _debounce = Timer(
      immediate ? Duration.zero : const Duration(seconds: 2),
      () => syncNow(),
    );
  }

  void markConflictsSeen() => state = state.copyWith(unreadConflicts: const []);

  /// Runs one sync round now. Concurrent calls coalesce into one extra round.
  Future<void> syncNow() async {
    final repo = _repo;
    final ws = ref.read(linkedWorkspaceProvider);
    final root = ref.read(workspaceRootProvider);
    if (repo == null || ws == null || root == null) return;
    if (repo.currentUser == null) return;
    if (ref.read(workspaceKeyProvider) != WorkspaceKeyPhase.unlocked) return;
    final keys = ref.read(workspaceKeyProvider.notifier);
    final cipher = keys.cipher;
    if (cipher.workspaceId != ws ||
        repo.currentUser?.id != ref.read(cloudUserProvider).value?.id) {
      return;
    }
    if (_active != null) {
      _again = true;
      return;
    }
    final cancel = _active = CancelToken();
    _retry?.cancel();
    state = state.copyWith(
      phase: SyncPhase.syncing,
      clearMessage: true,
      clearRetry: true,
    );
    try {
      final ready = await ref.read(coreSessionProvider.future);
      if (!ready || cancel.isCancelled) return;
      final core = ref.read(coreServiceProvider);
      final info = await core.workspaceInfo();
      cancel.throwIfCancelled();
      if (info.workspaceId != ws) {
        throw const CoreException(
          CoreErrorCode.invalidState,
          'This folder belongs to a different workspace than the linked one',
        );
      }
      if (_registeredDevices.add('${repo.currentUser!.id}:${info.deviceId}')) {
        await repo.registerDevice(
          deviceId: info.deviceId,
          name: deviceName(),
          platform: devicePlatform(),
        );
      }
      cancel.throwIfCancelled();
      final engine = SyncEngine(
        cipher: cipher,
        core: core,
        cloud: repo,
        cursors: SyncPrefsCursorStore(ref),
        workspaceRoot: info.workspaceRoot,
        stateDir: info.stateDir,
      );
      final report = await engine.syncOnce(ws, cancel: cancel);
      cancel.throwIfCancelled();
      _failures = 0;
      final pending = (await core.workspaceInfo()).pendingCount;
      cancel.throwIfCancelled();
      final rejected = report.rejected.isNotEmpty;
      state = state.copyWith(
        phase: rejected ? SyncPhase.error : SyncPhase.idle,
        pending: pending,
        lastSyncAt: DateTime.now(),
        lastReport: report,
        message: rejected
            ? 'The server refused ${report.rejected.length} change(s): '
                  '${report.rejected.first.code ?? 'error'}. They are kept on '
                  'this device.'
            : null,
        clearMessage: !rejected,
        totalDelta:
            state.totalDelta + (report.deltaStats ?? const DeltaStats()),
        totalUploadedBytes: state.totalUploadedBytes + report.bytesUploaded,
        totalDownloadedBytes:
            state.totalDownloadedBytes + report.bytesDownloaded,
        unreadConflicts: [...state.unreadConflicts, ...report.conflictBranches],
      );
      if (report.hasChanges) ref.invalidate(workspaceFilesProvider);
    } on Object catch (e) {
      if (cancel.isCancelled) return;
      if (e is CoreException && !e.code.retryable) {
        state = state.copyWith(
          phase: SyncPhase.error,
          message: describeSyncError(e),
        );
        return;
      }
      _failures++;
      final offline = e is CloudException && e.offline;
      final delay = Duration(
        seconds: (5 * (1 << (_failures - 1).clamp(0, 6))).clamp(5, 300),
      );
      state = state.copyWith(
        phase: offline ? SyncPhase.offline : SyncPhase.error,
        message: describeSyncError(e),
        nextRetryAt: DateTime.now().add(delay),
      );
      _retry = Timer(delay, syncNow);
    } finally {
      if (identical(_active, cancel)) _active = null;
      if (!cancel.isCancelled && _again) {
        _again = false;
        _schedule();
      }
    }
  }

  /// Creates the cloud workspace for the open folder and links it.
  Future<void> linkCurrentWorkspace(String name) async {
    final repo = _repo;
    final member = repo?.currentUser?.id;
    final root = ref.read(workspaceRootProvider);
    if (repo == null || member == null || root == null || _linking) return;
    _linking = true;
    try {
      final ready = await ref.read(coreSessionProvider.future);
      final core = ref.read(coreServiceProvider);
      // An unlinked encrypted store can be linked again without opening it
      // in plaintext or issuing a replacement key.
      if (!ready && core is EncryptedWorkspaceCore) {
        final stateDir = await ref.read(stateDirResolverProvider)(root);
        final stored = await core.storedWorkspace(stateDir);
        if (stored != null &&
            stored.encrypted &&
            (await repo.listWorkspaces()).any(
              (w) => w.id == stored.workspaceId,
            )) {
          await ref
              .read(linkedWorkspaceProvider.notifier)
              .set(stored.workspaceId);
          return;
        }
        throw const CoreException(CoreErrorCode.cryptoError);
      }
      final info = await core.workspaceInfo();
      final existing = await repo.listWorkspaces();
      if (!existing.any((w) => w.id == info.workspaceId)) {
        // Only the creator provisions a key. Joining or re-linking a workspace
        // must never generate a replacement for a missing key.
        final store = WorkspaceKeyStore(
          ref.read(secureStoreProvider),
          member,
          info.workspaceId,
        );
        await store.setup();
        if (repo.currentUser?.id != member) return;
        await repo.createWorkspace(id: info.workspaceId, name: name);
      }
      if (repo.currentUser?.id != member ||
          ref.read(workspaceRootProvider) != root) {
        return;
      }
      await ref.read(linkedWorkspaceProvider.notifier).set(info.workspaceId);
      ref.invalidate(cloudWorkspacesProvider);
    } finally {
      _linking = false;
    }
  }

  Future<void> unlink() async {
    await ref.read(linkedWorkspaceProvider.notifier).set(null);
  }
}

final syncControllerProvider = NotifierProvider<SyncController, SyncState>(
  SyncController.new,
);
