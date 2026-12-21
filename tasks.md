# ChronoVault Development Plan

The plan is designed for two developers working simultaneously. Each workstream has a clear contract so neither person needs to wait for unfinished UI or backend code.

## Status (2026-12-21)

| Task | Status | Where | Verification |
|------|--------|-------|--------------|
| M1 Contract freeze | ✅ Done | `contracts/`, `core/include/chronovault/chronovault_c.h` | Fixture round-trip tests (C++ and Dart) |
| CV-01 Core foundation | ✅ Done | `core/src/foundation`, `core/include/chronovault/*.h` | `test_foundation*` |
| CV-02 Operation engine | ✅ Done | `core/src/ops`, `docs/core/ops.md` | `test_ops_*` |
| CV-03 Version graph | ✅ Done | `core/src/graph`, `docs/core/graph.md` | `test_graph_*` (includes 100k-version perf) |
| CV-04 Snapshot and integrity | ✅ Done | `core/src/snapshot`, `docs/core/snapshot.md` | `test_snapshot_*` |
| CV-05 Offline sync engine | ✅ Done | `core/src/sync`, `docs/core/sync.md` | `test_sync_*` (two-device conflict simulation) |
| CV-06 Native packaging and performance | 🟡 CV-06a done, CV-06b next | `core/src/workspace`, `core/src/capi`, `docs/core/workspace.md` | CV-06a (engine wiring + C ABI, desktop): `test_workspace`, `test_capi`. CV-06b next: iOS/Android build integration, benchmarks, profiling |
| CV-07 Flutter shell | ✅ Done | `app/`, `docs/app.md` | `flutter analyze` clean, `flutter test` 43 passing |
| CV-08 Main user experience | ✅ Done | `app/lib/features/{workspace,editor,history,compare,recovery,stacks}`, `app/lib/features/common/core_ui.dart` | Widget tests in `app/test/features/`; runs on the real core |
| CV-09 Supabase foundation | ✅ Done | `supabase/`, `docs/supabase.md` | `supabase/tests/run_local.sh`: 7/7 SQL suites |
| CV-10 Auth and device sync UX | ✅ Done | `app/lib/cloud/`, `app/lib/features/{sync,auth}`, migration `20261221000009`, `docs/cloud.md` | `test/cloud/sync_engine_test.dart` (two real cores, fake server), SQL `09_sync_seq_members.sql`, `scripts/live_smoke.sh` (production, passed 2026-12-21) |
| CV-11 FFI integration | ✅ Done | `app/lib/core/ffi/`, `app/lib/core/factory/`, `docs/cloud.md` | `test/core/ffi_core_service_test.dart` (10 tests against libchronovault) |
| CV-12 Product hardening | 🟡 Partly done | Settings, crash-report hook (`app/lib/app/crash_reporting.dart`), shortcuts, CI (`.github/workflows/`) | Widget tests; CI on push. Open: ARB localization of the new screens, release signing, mobile packaging of libchronovault (with CV-06b) |
| CV-13 AI Version Review | ✅ Done | `app/lib/review/`, `app/lib/features/review/`, `supabase/functions/review-version/` (Gemini) | `test/review/`, `deno test …/review_test.ts`, live smoke test (cache hit verified) |
| CV-14 Tamper-evident history | ✅ Done | `core/include/chronovault/integrity.h`, `docs/core/integrity.md`, migration `20261221000008` | `test_foundation_integrity` (golden vectors), `test_graph_version_tree`, `test_workspace`, `cli_e2e`, SQL `08_version_hash.sql` |
| CV-15 End-to-end encryption | 🟢 Committed, not started | `IBlobCipher` boundary exists (CV-04) | Add-on #2 |
| CV-16 Delta sync stats | 🟡 App side done | Sync page shows bytes up/down per sync and per session | Core counters for snapshots still open (Developer 1) |
| CV-17 `cv` CLI | ✅ Done | `core/tools/cv`, `docs/cli.md` | `cli_e2e` (two devices + conflict + tamper detection) |
| CV-18 Auto-capture file watcher | 🟡 After M2 | — | Add-on #5 |
| CV-19 Time-travel scrubber | ✅ Done | `app/lib/features/history/file_history_page.dart`, `CoreService.readTextAt` | Widget test in `app/test/features/` |
| CV-20 Structure-aware diffs | 🔵 Backlog | — | Add-on #7 |
| CV-21 Natural-language history search | ⚪ Later | — | Add-on #8 |
| CV-22 Retention and storage dashboard | ⚪ Later | — | Add-on #9 |
| M2 Local vertical slice | ✅ Done | Flutter UI on the real core | FFI tests + widget tests |
| M3 Cloud vertical slice | ✅ Done | Supabase project `chronovault` | `scripts/live_smoke.sh`: auth, upload, second device, history + content download, conflict as branch |
| M3.5 Explainable history | ✅ Done | Compare + AI review | Works with AI off (consent off, or offline heuristic reviewer) |
| M4 Release candidate | ⏳ Pending | — | Needs CV-06b packaging, signing, cross-platform runs |

Legend: 🟢 committed to now, 🟡 after M2 if on schedule, 🔵 high-impact backlog, ⚪ nice to have later.

Setup and run instructions for everything are in [docs/getting-started.md](docs/getting-started.md). Cloud, sync, AI review and deployment: [docs/cloud.md](docs/cloud.md).

**Open items for Developer 1 found during Dev-2 integration:** (1) blob transfer in the C ABI (`cv_blob_get`/`cv_blob_put` or similar), so a device can check out remote versions whose content it never had; the app works around it by moving content through the working tree, verified by hash (docs/cloud.md); (2) CV-15 encryption before blobs leave the device; (3) CV-06b mobile packaging so iOS/Android load libchronovault (desktop and tests work today).

**How to verify:**

- C++ core: `cmake -S . -B build -DCV_WARNINGS_AS_ERRORS=ON && cmake --build build -j && ctest --test-dir build`. 19 tests (18 executables + `cli_e2e`) also pass under ASan and UBSan (`-DCV_SANITIZE=ON`).
- Flutter: `cd app && flutter analyze && flutter test`
- SQL: `CV_START_TEMP_CLUSTER=1 bash supabase/tests/run_local.sh` (8 suites)

**Known follow-ups from the first batch** (pick up with CV-06 and CV-11):

- ~~**Wire the engine.**~~ Done in CV-06a (`Workspace`: hooks, `IHistorySink`, one shared `LamportClock`).
- **Blob transfer (needed for M3).** `cv_sync_import` records remote operations in history, but the ABI cannot move file content yet, so a pulled change only reaches the working folder if its blob is already local. Add blob export/import calls (with CV-15 encryption) before the cloud vertical slice.
- **Large files.** `IWorkspaceFs` has no streaming read or write, so whole files are loaded into memory. Add streaming before supporting very large files.
- **Garbage collection.** `IContentStore` has no delete or list, so there is no GC for orphaned chunks.
- **Encryption.** Only `NullCipher` and the test-only `XorTestCipher` exist. Production needs a platform AEAD.
- **Diff and branch metadata.** Diff hunks may contain git-style `\ No newline at end of file` lines, so the UI must tolerate them. Branch archival is persisted as `archived_branch_ids` in the tree JSON. The schema has no field for it yet.
- **Contract additions.** Supabase `push_operations` accepts optional `branch_id`, `label` and `manifest_id`, and `pull_operations` returns `branch_id`. These are additive. Real-Supabase-only behaviour still needs checking: Storage keys containing `:`, Realtime, PostgREST `"limit"` argument, service-role bypass.
- **Flutter.** `CoreService` adds `listFiles` and `readFile`, which are not in the C ABI. The real adapter implements them with `dart:io`. The Android folder picker path needs a device check on Android 11 and later.

**Notes for CV-11** (behaviour of the real core that the mock differs from):

- `cv_engine_open_workspace` (new) takes the shared `workspace_id`. Use it instead of `cv_engine_open`, so that every device derives the same root version.
- The first operation at the root has `parent_version_id: null`, per the contract. The root version is client-only.
- `cv_branch_create` does **not** switch branches (the mock does, like `git checkout -b`). Follow it with `cv_checkout(branch.head_version_id)`.
- `cv_restore` records **one operation per changed file** (`restore`, or `delete` for a file absent from that version) and returns `{"operation": last, "operations": [...]}`. The mock records a single multi-file operation with path `.`, which the core's path rules reject.
- `cv_checkout` returns `conflict` instead of overwriting unrecorded local edits. `cv_undo`/`cv_redo` return `conflict` if the file changed since the operation.
- New optional JSON fields: `Operation.version_hash`, `Version.operation_hash`, `Version.version_hash`. New results: `WorkspaceInfo`, `VerifyResult` (`contracts/operation.schema.json`).

## Working agreement

- Developer 1 owns the C++ core and public interfaces.
- Developer 2 owns Flutter, Supabase integration, and product UX.
- Both work from `main` using short feature branches and pull requests.
- Interfaces are agreed in headers, JSON schemas, and mock repositories before implementation.
- Every milestone includes tests, documentation, and an AI implementation brief in the relevant issue or branch.

## Developer 1 — Core engine and native systems

### CV-01 Core foundation

Create the CMake C++20 project, platform-neutral modules, error model, logging, UUID utilities, and test harness. Define the stable C ABI consumed by Dart FFI.

### CV-02 Operation engine

Implement command-based file operations for create, edit, rename, move, delete, and restore. Add custom linked-list `UndoStack` and `RedoStack`, with underflow handling and operation serialization.

### CV-03 Version graph

Implement immutable version nodes, branch creation, parent links, checkout, comparison metadata, and restoration. Add invariants that prevent cycles and invalid parent references.

### CV-04 Snapshot and integrity layer

Implement snapshot manifests, chunking strategy, SHA-256 hashing, content deduplication, workspace-root path validation, and encrypted blob boundaries. Include large-file and interrupted-write tests.

### CV-05 Offline sync engine

Implement a durable local operation queue, retry policy, idempotency keys, Lamport ordering, remote-operation import, and conflict-to-branch conversion. Use a mock `ISyncTransport` so this work does not depend on Supabase.

### CV-06 Native packaging and performance

Create desktop/mobile native build integration, benchmark stack and graph operations, profile large workspaces, and expose cancellation for long scans and restores.

## Developer 2 — Flutter product and cloud systems

### CV-07 Flutter shell

Create the Flutter application for Windows, macOS, iOS, and Android. Add routing, responsive layouts, permission flows, secure local preferences, and a mock core adapter matching the agreed FFI contract.

### CV-08 Main user experience

Build workspace browser, file actions, editor, undo/redo controls, recovery center, branch timeline, version comparison, restore flow, and stack visualizer using mock data first.

### CV-09 Supabase foundation

Create SQL migrations for users, workspaces, members, devices, versions, operations, branches, and snapshot manifests. Add RLS policies, storage buckets, indexes, seed data, and a Dart repository interface with a local fake implementation.

### CV-10 Authentication and device sync UX

Implement sign-in, workspace membership, device registration, upload/download status, offline indicators, retry controls, conflict notifications, and realtime invalidation. Keep privileged work behind interfaces so Edge Functions can be added later.

### CV-11 FFI integration

Connect Flutter to the C ABI behind an injectable `CoreService`. Map native errors to user-facing states, stream progress events, and ensure heavy work runs away from the UI isolate.

### CV-12 Product hardening

Add accessibility, keyboard shortcuts, localization structure, crash reporting hooks, secure-storage integration, UI tests, and release packaging workflows for all four platforms.

### CV-13 AI Version Review

Build the opt-in review pipeline over deterministic diffs. Define a provider interface, privacy and consent settings, prompt/context limits, model metadata, review caching, retry and failure states, and UI for summaries, risk flags, side-by-side comparison, and version recommendations. AI output must remain advisory and must never modify files automatically. Add a fake provider for tests and keep cloud-provider credentials out of clients where possible.

## Add-ons (ranked by impact vs effort)

**Decision:** commit to CV-14, CV-15 and CV-17 now, since CV-03 and CV-04 already provide most of the groundwork. Add CV-18 after M2 if the schedule allows. Every add-on follows the AI_CONTEXT.md definition of done: implementation, tests, error handling, docs and a reproducible verification command.

### High impact, low effort

#### CV-14 Tamper-evident history (Developer 1) — add-on #1

Each version also hashes its parent's hash, Merkle/Git-style: `version_hash = sha256(canonical(version fields, operation hash, manifest_hash, sorted parent version_hashes))`. This lets us pitch "provable, audit-ready history".
- **Core:** compute the hash on insert in `graph::VersionTree`, run `verify_chain()` on load and on every import, and return `integrity_failure` on mismatch.
- **Contract:** add an optional `version_hash` field to `Version` and an append-only `version_hash` column in Supabase, with a server-side recomputation check later.
- **Sync:** remote versions whose hash doesn't recompute are rejected, never silently accepted.
- **Effort:** about a day, since SHA-256 and canonical manifest hashing already exist.

#### CV-15 End-to-end, zero-knowledge encryption (Developer 1 core, Developer 2 key UX) — add-on #2

Chunks are encrypted on the device, so Supabase only ever stores ciphertext. Content hashes stay over plaintext for dedup, so blob names must not leak content.
- **Core:** a production `IBlobCipher` using a platform AEAD (AES-256-GCM or XChaCha20-Poly1305), with per-chunk nonces and the key id stored in the blob header. Address uploaded blobs by keyed hash (HMAC of the plaintext hash) so the server can't confirm guessed content.
- **Keys:** a workspace key wrapped per device and per member. The master key lives in platform secure storage (Keychain, Keystore, DPAPI). Add recovery-key export, and a rotation plan written up even if rotation itself ships later.
- **App:** setup and unlock flow, a recovery-key screen, and clear "we can't recover your data without this key" copy.
- **Tests:** tampered ciphertext gives `crypto_error`, the wrong key fails, and nothing readable reaches the fake transport or storage.

#### CV-16 Delta sync stats (Developer 1 counters, Developer 2 UI) — add-on #3

Only new chunks get uploaded, so the UI can show something like "3.2 MB changed, 48 KB uploaded". This makes the dedup work visible.
- **Core:** the snapshot and sync paths report logical bytes changed, new chunk bytes, reused chunk bytes and uploaded bytes. Expose this through a JSON field on snapshot and sync results (additive ABI change).
- **App:** a per-sync summary chip plus totals on the sync screen.

#### CV-17 `cv` CLI on the C ABI (Developer 1) — add-on #4

A small command-line tool linked against the same C ABI as Flutter. It's useful for testing and demos and proves the core works without the UI.
- **Commands:** `cv init`, `cv status`, `cv exec create|edit|rename|move|delete`, `cv undo`, `cv redo`, `cv log`, `cv branch`, `cv checkout`, `cv diff A B`, `cv restore`, `cv snapshot`, `cv sync --mock`, `cv verify` (with CV-14). Output is human-readable by default with a `--json` flag.
- **Tests:** CTest end-to-end scripts that drive a temp workspace.
- **Dependency:** needs the CV-06 C ABI implementation. Build it alongside CV-06, since it's the ABI's first real consumer.

### High impact, medium effort

#### CV-18 Auto-capture with a file watcher (Developer 1) — add-on #5, after M2

Snapshot automatically on save, like Time Machine for a folder. This turns the product from manual version control into a safety net that just runs.
- **Watchers:** use efsw, or native watchers (ReadDirectoryChangesW on Windows, FSEvents on macOS, inotify on Linux and Android) behind an `IWorkspaceWatcher` interface with a fake for tests.
- **Behaviour:** debounce and coalesce bursts, write ignore rules (temp and swap files, `.chronovault`), and limit watching to the selected workspace root. It must never watch the whole device.
- **Resilience:** pause and resume, battery and size limits on mobile, and a periodic rescan as a fallback, since iOS has no background watching.
- **Records:** captured changes become ordinary operations, so undo, history and sync work unchanged.

#### CV-19 Time-travel scrubber (Developer 2) — add-on #6

A slider that scrubs through a file's history. It's the best demo moment.
- **App:** per-file version list (from history and manifests), a slider with ticks per version, and live preview with the diff against the previous position. Add keyboard arrows and a "restore this version" action that records a restore operation.
- **Performance:** prefetch and cache neighbouring versions, and keep it smooth on large histories.

#### CV-20 Structure-aware diffs (Developer 1 core, Developer 2 rendering) — add-on #7

Use tree-sitter for code, JSON and Markdown. This also makes the AI review much better.
- **Core:** a `StructuredDiff` alongside the line diff, with added, removed, moved and changed nodes (functions, keys, headings). The line diff stays the authoritative fallback.
- **Grammars:** ship a small set first (JSON, Markdown, Dart, C++, TypeScript, Python). Unknown types fall back to the line diff.
- **App:** node-level change list, collapse of unchanged regions, and structured context passed to `ReviewProvider` (CV-13).

### Nice to have later

#### CV-21 Natural-language history search (Developer 2) — add-on #8

Queries like "the version where I added the pricing table", built on the AI review pipeline (CV-13).
- **Index:** review summaries and diff metadata, with embeddings or keyword search, cached per version pair.
- **Rules:** opt-in and advisory. Results link to versions and exact diffs.

#### CV-22 Retention policies and storage dashboard (both developers) — add-on #9

- **Core:** retention rules such as keep all for 7 days, daily for 30 days, then weekly. Rules never drop branch heads or pinned versions. This needs a chunk reference count and garbage collection, which fills the current `IContentStore` delete/list gap.
- **App:** a storage dashboard showing logical size, stored size and how much dedup saved, per workspace.

### Skip: real-time collaborative editing (CRDTs)

Out of scope. It's a scope trap that could easily take longer than the rest of the project, and the current plan is already big for two people. Divergent edits remain visible branches (see ARCHITECTURE.md, Sync model).

## Joint integration milestones

### M1 — Contract freeze

Agree on C ABI, operation JSON, Supabase schema, error codes, and fixture files. Both developers can then work against mocks.

### M2 — Local vertical slice

Create, edit, undo, redo, branch, compare, and restore a file locally with the real C++ core and Flutter UI.

### M3 — Cloud vertical slice

Authenticate, upload a version, open the same workspace on a second device, download history, and show a deliberate conflict as a branch.

### M3.5 — Explainable history

Select two versions, render the exact diff, request an AI Version Review with explicit consent, cache the result, and show the summary beside the diff. Verify that the feature still works with AI disabled.

### M4 — Release candidate

Run cross-platform tests, security review, crash recovery tests, performance benchmarks, backup/restore tests, and produce signed development builds.

## Suggested first parallel batch

Developer 1 starts CV-01 and CV-02. Developer 2 starts CV-07 and CV-09 using mocked contracts. CV-03, CV-08, and CV-10 can proceed after the initial schemas are written. No one should wait for a finished backend to build screens or for finished screens to test the core.
