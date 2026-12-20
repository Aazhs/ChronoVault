# ChronoVault Development Plan

The plan is designed for two developers working simultaneously. Each workstream has a clear contract so neither person needs to wait for unfinished UI or backend code.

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
