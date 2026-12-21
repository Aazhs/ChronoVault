import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../cloud/cloud_providers.dart';
import '../core/contracts/contracts.dart';
import 'crash_reporting.dart';
import '../core/core_service.dart';
import '../core/factory/core_factory.dart';
import '../core/prefs/app_preferences.dart';
import '../core/prefs/secure_store.dart';
import '../features/onboarding/workspace_picker.dart';

// ---- Infrastructure (override in main()/tests) ------------------------------

/// Local preferences. Defaults to an in-memory fake; `main()` overrides it with
/// the shared_preferences implementation.
final preferencesProvider = Provider<AppPreferences>(
  (ref) => InMemoryAppPreferences(),
);

/// Secrets store. Defaults to an in-memory fake; `main()` overrides it with
/// flutter_secure_storage.
final secureStoreProvider = Provider<SecureStore>(
  (ref) => InMemorySecureStore(),
);

/// Persistent device UUID (generated on first use).
final deviceIdProvider = FutureProvider<String>(
  (ref) => loadOrCreateDeviceId(ref.watch(secureStoreProvider)),
);

final workspacePickerProvider = Provider<WorkspacePicker>(
  (ref) => const PlatformWorkspacePicker(),
);

/// Resolves the private state directory for a workspace root. Falls back to
/// the system temp directory when path_provider is unavailable (tests).
final stateDirResolverProvider =
    Provider<Future<String> Function(String workspaceRoot)>((ref) {
      return (workspaceRoot) async {
        // No filesystem on the web preview target (mock core only).
        if (kIsWeb) return '/web-demo/state';
        Directory base;
        try {
          base = await getApplicationSupportDirectory();
        } on Object {
          base = Directory.systemTemp;
        }
        // Stable across runs (String.hashCode is not), so the native core
        // finds its history again on the next launch.
        final key = sha256
            .convert(utf8.encode(p.normalize(workspaceRoot)))
            .toString()
            .substring(0, 16);
        final dir = Directory(p.join(base.path, 'chronovault', 'state-$key'));
        await dir.create(recursive: true);
        return dir.path;
      };
    });

/// Crash reporting hook (CV-12); `main()` installs the real one.
final crashReporterProvider = Provider<CrashReporter>(
  (ref) => LocalLogCrashReporter(),
);

// ---- Core ---------------------------------------------------------------------

/// Chooses the core implementation once per app run (native FFI when
/// libchronovault loads, otherwise the demo mock). Tests override
/// [coreServiceProvider] directly.
final coreSelectionProvider = Provider<CoreSelection>((ref) {
  final selection = createCoreService();
  ref.onDispose(selection.service.dispose);
  return selection;
});

/// The core adapter every feature uses.
final coreServiceProvider = Provider<CoreService>(
  (ref) => ref.watch(coreSelectionProvider).service,
);

/// Opens the core for the selected workspace. Resolves to false when no
/// workspace is selected. Re-opens when the workspace changes.
final coreSessionProvider = FutureProvider<bool>((ref) async {
  final root = ref.watch(workspaceRootProvider);
  if (root == null) return false;
  final service = ref.watch(coreServiceProvider);
  final deviceId = await ref.watch(deviceIdProvider.future);
  final stateDir = await ref.read(stateDirResolverProvider)(root);
  if (!ref.mounted) return false;
  final workspace = ref.read(preferencesProvider).linkedWorkspaceId(root);
  // Never switch an existing state directory's mode in place. Fresh cloud
  // joins wait for explicit key import/unlock before creating any history.
  final stored = service is EncryptedWorkspaceCore
      ? await service.storedWorkspace(stateDir)
      : null;
  if (!ref.mounted) return false;
  if (service is EncryptedWorkspaceCore &&
      (stored?.encrypted ??
          (workspace != null && service.supportsEncryptedOpen))) {
    final phase = ref.watch(workspaceKeyProvider);
    if (phase != WorkspaceKeyPhase.unlocked) return false;
    final key = ref.read(workspaceKeyProvider.notifier).unlockedKey;
    if (key.workspaceId != workspace ||
        (stored != null && stored.workspaceId != workspace)) {
      throw const CoreException(CoreErrorCode.cryptoError);
    }
    await key.openEncrypted(
      service,
      workspaceRoot: root,
      stateDir: stateDir,
      deviceId: deviceId,
    );
  } else {
    await service.open(
      workspaceRoot: root,
      stateDir: stateDir,
      deviceId: deviceId,
      workspaceId: workspace,
    );
  }
  if (!ref.mounted) {
    await service.close();
    return false;
  }
  ref.onDispose(() => service.close());
  return true;
});

/// All core events (state changes and progress).
final coreEventsProvider = StreamProvider<CoreEvent>(
  (ref) => ref.watch(coreServiceProvider).events,
);

/// State-change notifications only. Data providers watch this to refetch.
final coreStateChangesProvider = StreamProvider<CoreStateChanged>(
  (ref) => ref
      .watch(coreServiceProvider)
      .events
      .where((e) => e is CoreStateChanged)
      .cast<CoreStateChanged>(),
);

/// Opens the session, subscribes to state changes and returns the service.
Future<CoreService> _readyService(Ref ref) async {
  final ready = await ref.watch(coreSessionProvider.future);
  if (!ready) {
    throw const CoreException(
      CoreErrorCode.invalidState,
      'No workspace selected',
    );
  }
  ref.watch(coreStateChangesProvider);
  return ref.watch(coreServiceProvider);
}

/// Version graph, refreshed after every state change.
final historyProvider = FutureProvider<HistorySnapshot>(
  (ref) async => (await _readyService(ref)).history(),
);

/// Undo/redo stacks, refreshed after every state change.
final stackStateProvider = FutureProvider<StackState>(
  (ref) async => (await _readyService(ref)).stackState(),
);

/// Working-tree file list, refreshed after every state change.
final workspaceFilesProvider = FutureProvider<List<WorkspaceFile>>(
  (ref) async => (await _readyService(ref)).listFiles(),
);

// ---- Preferences as reactive state ---------------------------------------------

class ThemeModeController extends Notifier<ThemeMode> {
  @override
  ThemeMode build() => ref.watch(preferencesProvider).themeMode;

  Future<void> set(ThemeMode mode) async {
    state = mode;
    await ref.read(preferencesProvider).setThemeMode(mode);
  }
}

final themeModeProvider = NotifierProvider<ThemeModeController, ThemeMode>(
  ThemeModeController.new,
);

class OnboardingController extends Notifier<bool> {
  @override
  bool build() => ref.watch(preferencesProvider).onboardingDone;

  Future<void> complete() async {
    state = true;
    await ref.read(preferencesProvider).setOnboardingDone(true);
  }
}

final onboardingDoneProvider = NotifierProvider<OnboardingController, bool>(
  OnboardingController.new,
);

/// Absolute path of the selected workspace, or null.
class WorkspaceRootController extends Notifier<String?> {
  @override
  String? build() => ref.watch(preferencesProvider).lastWorkspace;

  Future<void> select(String path) async {
    state = path;
    await ref.read(preferencesProvider).setLastWorkspace(path);
  }

  Future<void> clear() async {
    state = null;
    await ref.read(preferencesProvider).setLastWorkspace(null);
  }
}

final workspaceRootProvider =
    NotifierProvider<WorkspaceRootController, String?>(
      WorkspaceRootController.new,
    );

class AiConsentController extends Notifier<bool> {
  @override
  bool build() => ref.watch(preferencesProvider).aiReviewConsent;

  Future<void> set(bool value) async {
    state = value;
    await ref.read(preferencesProvider).setAiReviewConsent(value);
  }
}

/// Opt-in consent for AI Version Review. Default false.
final aiReviewConsentProvider = NotifierProvider<AiConsentController, bool>(
  AiConsentController.new,
);
