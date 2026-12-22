import 'dart:async';
import 'dart:io' show Directory, Platform;

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:uuid/uuid.dart';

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
    final prefs = ref.watch(preferencesProvider);
    return root == null || prefs.syncStopped(root)
        ? null
        : prefs.linkedWorkspaceId(root);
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

/// Never auto-select a shared workspace. Server creation time and UUID make
/// this stable across renames, locales and unordered membership responses.
CloudWorkspace? _defaultWorkspace(List<CloudWorkspace> workspaces) {
  final owned = workspaces.where((w) => w.role == 'owner').toList()
    ..sort((a, b) {
      final order = (a.createdAt?.microsecondsSinceEpoch ?? 0).compareTo(
        b.createdAt?.microsecondsSinceEpoch ?? 0,
      );
      return order == 0 ? a.id.compareTo(b.id) : order;
    });
  return owned.firstOrNull;
}

final defaultWorkspaceProvider = FutureProvider.autoDispose<CloudWorkspace?>(
  (ref) async =>
      _defaultWorkspace(await ref.watch(cloudWorkspacesProvider.future)),
);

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
  SyncPrefsCursorStore(this.ref, this.root);
  final Ref ref;
  // Each folder has its own history. A second folder must pull from zero,
  // even if the previous folder already acknowledged thousands of changes.
  final String root;
  @override
  int pullCursor(String workspaceId) =>
      ref.read(preferencesProvider).pullCursor('$workspaceId:$root');
  @override
  Future<void> setPullCursor(String workspaceId, int seq) =>
      ref.read(preferencesProvider).setPullCursor('$workspaceId:$root', seq);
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
    final root = ref.watch(workspaceRootProvider);
    final workspace =
        ref.watch(linkedWorkspaceProvider) ??
        (root == null
            ? null
            : ref.watch(preferencesProvider).linkedWorkspaceId(root));
    final storage = ref.watch(secureStoreProvider);
    ref.onDispose(() {
      _session++;
      _key = null;
    });
    _store = member == null || workspace == null
        ? null
        : WorkspaceKeyStore(storage, member, workspace);
    final store = _store;
    if (store == null) return WorkspaceKeyPhase.setup;
    unawaited(_restoreDeviceKey(store, _session));
    return WorkspaceKeyPhase.locked;
  }

  Future<void> _restoreDeviceKey(WorkspaceKeyStore store, int session) async {
    try {
      final key = await store.read();
      // Explicit lock, user changes and manual unlock supersede this read.
      if (key == null || session != _session || !ref.mounted) return;
      _key = key;
      state = WorkspaceKeyPhase.unlocked;
    } on CoreException {
      // Leave the manual unlock and recovery actions available.
    }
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
    final store = _store;
    if (store == null) {
      throw const CloudException('Sign in and link this folder first.');
    }
    final key = await store.read();
    if (_session != session) return;
    _key = key;
    if (key != null) {
      state = WorkspaceKeyPhase.unlocked;
      return;
    }
    state = WorkspaceKeyPhase.needsRecovery;
    final repo = ref.read(cloudRepositoryProvider);
    if (repo == null) return;
    final account = await repo.accountKey;
    if (_session != session ||
        account == null ||
        account.member != store.memberId) {
      return;
    }
    try {
      final envelope = await repo.accountEnvelope(
        store.memberId,
        store.workspaceId,
      );
      if (envelope == null) return;
      final code = await account.unwrap(store.workspaceId, envelope);
      if (code != null &&
          _session == session &&
          repo.currentUser?.id == store.memberId) {
        await importRecovery(code);
      }
    } on CloudException catch (e) {
      // Older servers have no envelope table. Manual recovery still works.
      if (e.code != 'PGRST205' && e.code != '42P01') rethrow;
    }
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
      // A stale link may itself prevent unlock after a cold start.
      if (keyPhase == WorkspaceKeyPhase.locked && !_linking) {
        _schedule(immediate: true);
      }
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
      if (next.value == true &&
          prev?.value == false &&
          ref.read(preferencesProvider).autoSync) {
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

  /// Reconcile the current workspace when returning to the app, even if
  /// connectivity never changed and the socket has already recovered.
  void catchUp() {
    if (_linking ||
        !ref.read(preferencesProvider).autoSync ||
        ref.read(linkedWorkspaceProvider) == null ||
        ref.read(workspaceKeyProvider) != WorkspaceKeyPhase.unlocked) {
      return;
    }
    _schedule(immediate: true);
  }

  void markConflictsSeen() => state = state.copyWith(unreadConflicts: const []);

  /// Runs one sync round now. Concurrent calls coalesce into one extra round.
  Future<void> syncNow() async {
    if (_linking) return;
    final repo = _repo;
    final ws = ref.read(linkedWorkspaceProvider);
    final root = ref.read(workspaceRootProvider);
    if (repo == null || ws == null || root == null) return;
    if (repo.currentUser == null) return;
    // Inspect the encrypted header before requiring an unlocked key. This
    // lets a device repair a stale link left by an older build after restart.
    final core = ref.read(coreServiceProvider);
    if (core is EncryptedWorkspaceCore) {
      final member = repo.currentUser!.id;
      bool current() =>
          ref.mounted &&
          repo.currentUser?.id == member &&
          ref.read(workspaceRootProvider) == root &&
          ref.read(linkedWorkspaceProvider) == ws;
      try {
        final stateDir = await ref.read(stateDirResolverProvider)(root);
        final stored = await core.storedWorkspace(stateDir);
        if (!current() || _linking) return;
        if (stored != null && stored.workspaceId != ws) {
          if (!core.isOpen) {
            // The encrypted local header is authoritative. Never discard
            // unopened history or bind it to a different account.
            final workspaces = await repo.listWorkspaces();
            if (!current()) return;
            if (!workspaces.any((w) => w.id == stored.workspaceId)) {
              throw const CloudException(
                'This folder belongs to another workspace. Sign in with its original account or open another workspace.',
              );
            }
            await ref
                .read(preferencesProvider)
                .setLinkedWorkspaceId(root, stored.workspaceId);
            if (!current()) return;
            ref.invalidate(linkedWorkspaceProvider);
            await ref.read(workspaceKeyProvider.notifier).unlock();
          } else {
            await _repairWorkspaceMismatch(root, ws);
          }
          return;
        }
      } on Object catch (error) {
        if (current()) {
          state = state.copyWith(
            phase: SyncPhase.error,
            message: describeSyncError(error),
          );
        }
        return;
      }
    }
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
      final info = await core.workspaceInfo();
      cancel.throwIfCancelled();
      if (info.workspaceId != ws) {
        await _repairWorkspaceMismatch(root, ws);
        _schedule(immediate: true);
        return;
      }
      final registration = '${repo.currentUser!.id}:${info.deviceId}';
      if (!_registeredDevices.contains(registration)) {
        await repo.registerDevice(
          deviceId: info.deviceId,
          name: deviceName(),
          platform: devicePlatform(),
        );
        _registeredDevices.add(registration);
      }
      cancel.throwIfCancelled();
      final engine = SyncEngine(
        cipher: cipher,
        core: core,
        cloud: repo,
        cursors: SyncPrefsCursorStore(ref, root),
        workspaceRoot: info.workspaceRoot,
        stateDir: info.stateDir,
      );
      final report = await engine.syncOnce(ws, cancel: cancel);
      cancel.throwIfCancelled();
      _failures = 0;
      final pending = (await core.workspaceInfo()).pendingCount;
      cancel.throwIfCancelled();
      final rejected = report.rejected.isNotEmpty;
      final skipped = report.needsAttention;
      final problem = rejected || skipped.isNotEmpty;
      state = state.copyWith(
        phase: problem ? SyncPhase.error : SyncPhase.idle,
        pending: pending,
        lastSyncAt: DateTime.now(),
        lastReport: report,
        message: rejected
            ? 'The server refused ${report.rejected.length} change(s): '
                  '${report.rejected.first.code ?? 'error'}. They are kept on '
                  'this device.'
            : skipped.isNotEmpty
            ? 'Could not update ${skipped.length} file(s), including ${skipped.first}. Check local edits and the source device.'
            : null,
        clearMessage: !problem,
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

  /// Repairs a stale preference left by an older device build or a folder
  /// that was linked before account workspaces became automatic. A folder
  /// with real history is never replaced. [connectAccountFolder] reports that
  /// case to the user instead of deleting anything.
  Future<void> _repairWorkspaceMismatch(String root, String linkedId) async {
    final repo = _repo;
    if (repo == null || repo.currentUser == null) return;
    final workspaces = await repo.listWorkspaces();
    final stillMember = workspaces.any((workspace) => workspace.id == linkedId);
    if (!stillMember) {
      await ref.read(preferencesProvider).setLinkedWorkspaceId(root, null);
      ref.invalidate(linkedWorkspaceProvider);
    }
    await connectAccountFolder(
      root,
      workspaceId: stillMember ? linkedId : null,
    );
  }

  /// Call after the user accepts [folder], before opening it locally. A fresh
  /// native store sees the cloud UUID and key on its very first open.
  Future<WorkspaceKeyPhase> connectAccountFolder(
    String folder, {
    String? workspaceId,
  }) => _connect(folder, workspaceId: workspaceId);

  /// An explicit project must never fall back to the account's default.
  /// Re-selecting a known folder reopens its original history and key.
  Future<WorkspaceKeyPhase> createWorkspaceFromFolder(
    String folder,
    String name,
  ) {
    final trimmed = name.trim();
    if (trimmed.isEmpty || trimmed.runes.length > 200) {
      throw const CloudException(
        'Use a workspace name between 1 and 200 characters.',
      );
    }
    return _connect(folder, folderName: trimmed);
  }

  Future<WorkspaceKeyPhase> _connect(
    String folder, {
    String? workspaceId,
    String? folderName,
  }) async {
    final repo = _repo;
    final member = repo?.currentUser?.id;
    if (repo == null || member == null) {
      throw const CloudException('Sign in to connect this folder.');
    }
    if (_linking || folder.trim().isEmpty) {
      throw const CloudException('Choose a folder and try again.');
    }
    _linking = true;
    final prefs = ref.read(preferencesProvider);
    final previous = ref.read(workspaceRootProvider);
    final linked = prefs.linkedWorkspaceId(folder);
    void checkSession(String? root) {
      if (!ref.mounted ||
          repo.currentUser?.id != member ||
          ref.read(cloudUserProvider).value?.id != member ||
          ref.read(workspaceRootProvider) != root) {
        throw const CloudException(
          'Account or folder changed. Please try again.',
        );
      }
    }

    // A caller can start setup from onboarding before a screen watches auth.
    // Keep the stream active while waiting for its initial session.
    final auth = ref.container.listen(cloudUserProvider, (_, _) {});
    try {
      final user = await ref.read(cloudUserProvider.future);
      if (user?.id != member && repo.currentUser?.id == member) {
        // An immediate sign-in can race a queued signed-out stream event.
        ref.invalidate(cloudUserProvider);
        await ref.read(cloudUserProvider.future);
      }
      checkSession(previous);
      final workspaces = await repo.listWorkspaces();
      checkSession(previous);
      final core = ref.read(coreServiceProvider);
      final stateDir = await ref.read(stateDirResolverProvider)(folder);
      final stored = core is EncryptedWorkspaceCore
          ? await core.storedWorkspace(stateDir)
          : null;
      final openInfo = previous == folder && core.isOpen
          ? await core.workspaceInfo()
          : null;
      final local = stored?.workspaceId ?? openInfo?.workspaceId;
      checkSession(previous);
      final known = workspaces.map((w) => w.id).toSet();
      final target =
          workspaceId ??
          linked ??
          (known.contains(local)
              ? local
              : folderName == null
              ? _defaultWorkspace(workspaces)?.id
              : null);
      if (target != null && !known.contains(target)) {
        throw const CloudException(
          'This account cannot access the linked workspace.',
        );
      }
      final replacingUntouchedLocal =
          local != null &&
          target != null &&
          local != target &&
          openInfo != null &&
          openInfo.versionCount <= 1 &&
          openInfo.pendingCount == 0 &&
          (await Directory(folder).list(followLinks: false).toList()).isEmpty;
      if ((linked != null && linked != target) ||
          (local != null &&
              target != null &&
              local != target &&
              !replacingUntouchedLocal)) {
        throw const CloudException(
          'This folder has different history. Choose another folder.',
        );
      }
      if (replacingUntouchedLocal) {
        await core.close();
        final state = Directory(stateDir);
        if (await state.exists()) await state.delete(recursive: true);
      }
      final id = target ?? local ?? const Uuid().v4();
      if (target == null) {
        if (stored?.encrypted == true) {
          throw const CloudException(
            'Sign in with the account that owns this encrypted folder.',
          );
        }
        final account = await repo.accountKey;
        if (account == null || account.member != member) {
          throw const CloudException(
            'Sign in again with your password to set up sync.',
          );
        }
        checkSession(previous);
        final store = WorkspaceKeyStore(
          ref.read(secureStoreProvider),
          member,
          id,
        );
        final envelope = await account.wrap(await store.setup());
        checkSession(previous);
        try {
          await repo.createAccountWorkspace(
            member,
            id,
            envelope,
            folderName: folderName,
          );
        } on CloudException catch (e) {
          if (e.code == 'PGRST202' || e.code == '42883') {
            throw const CloudException(
              'This server needs an update before you can set up account sync.',
            );
          }
          rethrow;
        }
        checkSession(previous);
        ref.invalidate(cloudWorkspacesProvider);
      }
      checkSession(previous);
      if (prefs.linkedWorkspaceId(folder) != linked) {
        throw const CloudException('Folder link changed. Please try again.');
      }
      if (linked == null) {
        await prefs.setLinkedWorkspaceId(folder, id);
        checkSession(previous);
      }
      if (prefs.syncStopped(folder)) {
        await prefs.setSyncStopped(folder, false);
        checkSession(previous);
      }
      if (folder != previous) {
        await ref.read(workspaceRootProvider.notifier).select(folder);
      }
      ref.invalidate(linkedWorkspaceProvider);
      ref.invalidate(workspaceKeyProvider);
      checkSession(folder);
      if (ref.read(linkedWorkspaceProvider) != id) {
        throw const CloudException('Could not save this folder link.');
      }
      final keys = ref.read(workspaceKeyProvider.notifier);
      await keys.unlock();
      checkSession(folder);
      final phase = ref.read(workspaceKeyProvider);
      if (phase == WorkspaceKeyPhase.unlocked) {
        // Wait until the core has reopened with the account workspace. This
        // closes the untouched local bootstrap before auto-sync can race in.
        ref.invalidate(coreSessionProvider);
        if (!await ref.read(coreSessionProvider.future)) {
          throw const CloudException(
            'Could not open this folder. Try again from Sync.',
          );
        }
        checkSession(folder);
        // The initial timer can fire while the native store is still opening.
        if (prefs.autoSync) _schedule(immediate: true);
      }
      return phase;
    } finally {
      auth.close();
      _linking = false;
    }
  }

  Future<void> unlink() async {
    final root = ref.read(workspaceRootProvider);
    if (root == null) return;
    await ref.read(preferencesProvider).setSyncStopped(root, true);
    if (ref.mounted) ref.invalidate(linkedWorkspaceProvider);
  }
}

final syncControllerProvider = NotifierProvider<SyncController, SyncState>(
  SyncController.new,
);

/// Completes the normal account setup without making the user repeat the
/// folder-link action after sign-in. The visible sync card remains available
/// as a retry path when this background attempt fails.
final accountSyncBootstrapProvider =
    FutureProvider.autoDispose<WorkspaceKeyPhase?>((ref) async {
      final repo = ref.watch(cloudRepositoryProvider);
      final user = await ref.watch(cloudUserProvider.future);
      final root = ref.watch(workspaceRootProvider);
      final linked = ref.watch(linkedWorkspaceProvider);
      if (repo == null ||
          user == null ||
          root == null ||
          linked != null ||
          ref.watch(preferencesProvider).syncStopped(root)) {
        return null;
      }
      return ref
          .read(syncControllerProvider.notifier)
          .connectAccountFolder(root);
    });
