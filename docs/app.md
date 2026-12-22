# Flutter app (CV-07)

The Flutter client lives in `app/` (package `chronovault`, org `dev.chronovault`; Linux, Windows, macOS, iOS, Android). It talks to the C++ core only through the `CoreService` interface. Native builds use the [packaged C++ library](releases.md) through Dart FFI. Web previews and explicit demos use the mock.

## Running

Put Flutter and CMake on `PATH` and install a C++20 compiler.

```sh
cd app
flutter pub get
flutter gen-l10n      # also runs on build; generated files are committed under lib/l10n/
flutter analyze       # must report no issues
flutter test
flutter run -d macos  # or windows / ios / android
```

The Flutter 3.50 template imports `package:material_ui/material_ui.dart` instead of `package:flutter/material.dart` (the latter is deprecated). Use `material_ui` in all UI code.

## Folder layout and ownership

```
app/lib/
  main.dart                 entry point; overrides prefs/secure store providers
  app/                      CV-07 (shell owner): app.dart, router.dart, routes.dart,
    providers.dart          providers.dart, theme.dart, shell/ (AppShell, breakpoints)
  core/
    contracts/              Dart mirror of contracts/*.json + error codes
    core_service.dart       abstract CoreService, CoreEvent, WorkspaceFile
    cancel_token.dart       CancelToken
    mock/                   MockCoreService + line_diff.dart
    prefs/                  AppPreferences, SecureStore (+ in-memory fakes)
  features/<feature>/       one folder per feature, see below
  l10n/                     app_en.arb (+ generated AppLocalizations)
```

### Route table

Each feature exposes ONE public page widget from ONE file. Later agents replace only their folder and keep the widget name, file name and constructor.

| Route | Page widget | File | Owner |
|---|---|---|---|
| `/onboarding` (`?change=1` to re-pick) | `OnboardingPage` | `features/onboarding/onboarding_page.dart` | CV-07 (done) |
| `/workspace` (shell tab "Files") | `WorkspacePage` | `features/workspace/workspace_page.dart` | CV-08 |
| `/workspace/file?path=` (full screen) | `EditorPage(path)` | `features/editor/editor_page.dart` | CV-08 |
| `/workspace/file-history?path=` (full screen) | `FileHistoryPage(path)` (time-travel scrubber) | `features/history/file_history_page.dart` | CV-19 |
| `/history` (shell tab) | `HistoryPage` | `features/history/history_page.dart` | CV-08 |
| `/compare?from=&to=` (full screen) | `ComparePage(fromVersionId, toVersionId)` | `features/compare/compare_page.dart` | CV-08 |
| `/recovery` (shell tab) | `RecoveryPage` | `features/recovery/recovery_page.dart` | CV-08 |
| `/stacks` (inside shell, highlights "Files") | `StacksPage` | `features/stacks/stacks_page.dart` | CV-08 |
| `/sync` (shell tab) | `SyncPage` | `features/sync/sync_page.dart` | CV-10 |
| `/sign-in` (full screen) | `SignInPage` | `features/auth/sign_in_page.dart` | CV-10 |
| `/review?from=&to=` (full screen) | `ReviewPage(fromVersionId, toVersionId)` | `features/review/review_page.dart` | CV-13 |
| `/settings` (shell tab) | `SettingsPage` | `features/settings/settings_page.dart` | CV-12 |

Navigate with `AppRoutes` (`lib/app/routes.dart`), e.g. `context.go(AppRoutes.compare(a, b))`. Router guard: until onboarding is done and a workspace is selected, every route redirects to `/onboarding`; `/` goes to `/workspace`.

The shell (`lib/app/shell/`) shows a `NavigationRail` at widths >= 840 dp and a `NavigationBar` below. Full-screen routes (editor, compare, review, sign-in) use the root navigator and hide the shell. Pages bring their own `Scaffold`/`AppBar`. Use `Breakpoints.isWide(width)` / `WindowSize.of(context)` for adaptive layouts.

## Implemented screens

All pages listed above are implemented. Shared building blocks live in `features/common/core_ui.dart`: `AsyncBody`, error and empty states, `runCoreAction` (which maps `CoreException` to snackbars and keeps cancellation silent), `runWithProgress` (a modal dialog showing native progress events with a Cancel button), `UndoRedoButtons`, and the app-wide `CoreShortcuts` (Cmd/Ctrl+Z, Cmd/Ctrl+Shift+Z, Ctrl+Y). Cloud and AI review are described in [cloud.md](cloud.md).

## Sync a project folder

Sign in on both devices. On desktop, choose **Files → New workspace from folder**, pick the project folder and confirm its name. For the folder already open, use **Files → ⋮ → Sync this folder**. Each project has its own history and encrypted key. Creating another project leaves your default workspace in place.

On the phone, choose **Sync → Your workspaces → Open** beside the project. You can also reach the list from **Files → ⋮ → Your workspaces**. It refreshes when you return to the app and every 30 seconds while visible. Use the refresh button to check immediately. With automatic sync enabled, the open project catches up on resume and when its live connection returns. Each project downloads into its own app folder. A restored sign-in may ask you to confirm your password the first time you open a new project. Legacy workspaces without an account key may still need their recovery key.

The app tracks the open workspace. Yellow upload icons mark pending changes, including changes inside collapsed folders. Red icons mark failed queue entries. The initial scan and watcher skip Git metadata, common build and dependency directories, symbolic links and temporary files. They do not interpret a project's custom `.gitignore` rules.

## External file capture (CV-18)

Choose **Settings → Workspace → Record external saves** to capture external creates, edits and deletions for the selected folder. Capture starts on for new folders. The setting and a manual pause are saved locally per folder. **Pause capture** keeps the worker and its pending paths. **Resume capture** requests a rescan. Switching off stops the worker and drops pending events. A later start cannot infer deletions that occurred while stopped. Captured saves become ordinary undoable operations and follow the usual cloud sync settings.

`workspaceCaptureProvider` in `lib/app/workspace_capture.dart` owns one controller per open workspace session. The app listens across route changes. A locked encrypted store waits for unlock. Changing folders, closing the store or disposing the app tears down the listener and polling timer. The native engine joins the worker on close. Unsupported libraries and the demo core leave the control disabled.

The [native watcher](core/capture.md) enforces scope, symlink checks, debounce and exclusions for app state, temporary files, swap files and editor backups. These exclusions also cover the app's `.cv-sync.tmp` files. It periodically rescans the tree. The Flutter controller polls status off the UI thread and emits a core change event when the recorded count grows, refreshing history, files, stacks and the sync queue.

| Budget | Desktop | Android and iOS |
|---|---|---|
| Poll interval | 1 s | 3 s |
| Debounce | 500 ms | 1 s |
| Full rescan | 60 s | 120 s |
| Maximum file size | 32 MiB | 8 MiB |
| Maximum files per poll | 64 | 16 |

Desktop capture continues when minimized or when another editor has focus. On mobile, capture pauses when the app loses focus and resumes on return unless manually paused. No background service runs while the OS suspends the app.

Run `flutter test test/features/workspace_capture_test.dart test/core/ffi_core_service_test.dart` from `app/` for controller and native watcher coverage.

## CoreService and the C ABI

`lib/core/core_service.dart` mirrors `core/include/chronovault/chronovault_c.h` 1:1, async and Dart-typed. Every method throws `CoreException` (code enum `CoreErrorCode`, numeric values equal `CV_ERR_*`, string names equal `ErrorResponse.error.code`; `userMessage` gives the English UX text from `contracts/error_codes.md`).

| `CoreService` | C function | Result type |
|---|---|---|
| `open({workspaceRoot, stateDir, deviceId})` / `close()` | `cv_engine_open` / `cv_engine_close` | - |
| `execute(OperationRequest)` | `cv_execute` | `OperationResult{operation, stacks}` |
| `undo()` / `redo()` | `cv_undo` / `cv_redo` | `OperationResult` (operation = the recorded inverse, `revertsOperationId` = undone op) |
| `stackState()` | `cv_stack_state` | `StackState` |
| `history()` | `cv_history` | `HistorySnapshot{head, currentBranch, branches, versions}` |
| `createBranch(name, {fromVersionId})` | `cv_branch_create` | `Branch` |
| `checkout(versionId, {cancel, onProgress})` | `cv_checkout` | new head version id |
| `compare(a, b)` | `cv_compare` | `VersionComparison` |
| `restore(versionId, {path, cancel, onProgress})` | `cv_restore` | `Operation` (path null = whole workspace) |
| `snapshot({cancel, onProgress})` | `cv_snapshot` | `SnapshotManifest` |
| `syncPending()` / `syncAck(ids)` / `syncImport(ops)` | `cv_sync_*` | `List<QueuedOperation>` / void / `ImportResult` |
| `DeltaSyncCore.syncPendingWithStats()` / `syncAckWithReceipts(ids, hashes)` | `cv_sync_pending` / `cv_sync_ack` | `SyncPendingBatch` / `DeltaStats` |
| `CaptureCore` start, status, pause, resume and stop | `cv_capture_*` | `CaptureStatus` |
| `CancelToken` | `cv_cancel_token_*` | |
| `ProgressCallback(ProgressEvent{phase, done, total})` | `cv_progress_fn` | |
| `events` stream: `CoreStateChanged(revision, reason)`, `CoreProgress` | (host-side) | |

Two methods are NOT in the C ABI: `listFiles()` and `readFile(path)`. They give the workspace browser and editor the working tree. The FFI adapter should implement them with `dart:io` under the workspace root using the same path rules as the core (relative POSIX, no `..`, no symlink escape). Flag any ABI additions in the CV-11 review.

Mock behaviour worth knowing (`MockCoreService`): seeded demo workspace (README, notes/todo.md, src/greeting.txt; branches `main` and `experiment`; undo stack 3, redo stack 1); `createBranch` switches to the new branch; committing while the head is not the tip of the current branch creates `branch-N`; `restore` with `path: null` records an operation with path `.`; progress is simulated with a 40 ms step (`stepDelay`, use `Duration.zero` in tests); cancellation throws `cancelled` before any state is mutated.

The FFI adapter (CV-11) must: run native calls on a worker isolate, translate `{"error":{...}}` and non-zero status into `CoreException`, map `cv_progress_fn` to `onProgress` and `CoreProgress`, emit `CoreStateChanged` after each mutation, and parse JSON through the `fromJson` models.

## Providers (`lib/app/providers.dart`)

| Provider | Purpose |
|---|---|
| `coreServiceProvider` | `CoreService`; default `MockCoreService`. Override to swap the adapter. |
| `coreSessionProvider` | `FutureProvider<bool>`: opens the core for the selected workspace (false if none). |
| `coreEventsProvider`, `coreStateChangesProvider` | event streams from the service. |
| `historyProvider`, `stackStateProvider`, `workspaceFilesProvider` | data, refetched on every `CoreStateChanged`. |
| `preferencesProvider` | `AppPreferences` (default in-memory; `main()` overrides with shared_preferences). |
| `secureStoreProvider`, `deviceIdProvider` | `SecureStore` (flutter_secure_storage in `main()`), persisted device UUID. |
| `themeModeProvider`, `onboardingDoneProvider`, `workspaceRootProvider`, `aiReviewConsentProvider` | reactive preference notifiers. AI consent defaults to false. |
| `workspacePickerProvider` | `WorkspacePicker` (folder picker; iOS uses `<Documents>/ChronoVault`). |
| `stateDirResolverProvider` | maps a workspace root to the private core state dir. |
| `routerProvider` | the `GoRouter`. |

## Permissions and platform notes

ChronoVault never watches the whole device; the user picks a workspace folder in onboarding.

- macOS: App Sandbox with `files.user-selected.read-write` and `network.client` in both `DebugProfile.entitlements` and `Release.entitlements`.
- iOS: no folder picker; the app uses its Documents folder, exposed in the Files app via `UIFileSharingEnabled` and `LSSupportsOpeningDocumentsInPlace` in `Info.plist`.
- Android: only `INTERNET` and `ACCESS_NETWORK_STATE`. No broad storage permissions. `file_picker`'s path-returning folder picker is used because the native core needs a filesystem path; on Android 11+ the chosen path may not be directly readable. If that happens, CV-11 should fall back to the app-specific external/documents directory (`WorkspacePicker.defaultWorkspace`) or add SAF-to-copy handling. Needs verification on a device.
- Windows: no extra configuration.

## Conventions for later agents

- Never edit `pubspec.yaml`; all dependencies (riverpod, go_router, file_picker, secure storage, shared_preferences, path_provider, ffi, supabase_flutter, intl, collection, uuid, connectivity_plus, crypto, path; dev: mocktail, ffigen) are already present. If something is truly missing, report it instead.
- Touch only your feature folder (plus `test/features/<feature>/`). Do not edit `app/router.dart` for page changes; keep page widget names, files and constructors. New routes or providers shared across features go through the CV-07 owner.
- Put feature providers in `lib/features/<feature>/<feature>_providers.dart` (Riverpod `Notifier`/`FutureProvider`), reading `coreServiceProvider` and the shared providers above. Do not use `dart:ffi` outside the FFI adapter.
- Add strings to `lib/l10n/app_en.arb` only when needed (append new keys with a feature prefix; run `flutter gen-l10n`). Conflicts in the arb file are resolved by keeping both sets of keys.
- Use `CoreException.userMessage` for display; treat `cancelled` as silent; show retry for `retryable` codes.
- Tests: use `MockCoreService(stepDelay: Duration.zero)` and `InMemoryAppPreferences`/`InMemorySecureStore`; see `test/app/app_test.dart` for pumping the app at phone and desktop sizes.
- Models are hand-written (no build_runner). Fixture `test/fixtures/operations.json` is a copy of `contracts/fixtures/operations.json`; keep them in sync.
