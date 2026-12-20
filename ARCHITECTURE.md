# ChronoVault Architecture

## Product boundary

ChronoVault operates inside user-selected workspaces. It never silently watches the entire device. Every mutation creates an operation record and a recoverable snapshot or content delta.

## Components

### C++ core

A platform-neutral C++20 library contains the domain logic:

- `UndoStack` and `RedoStack` implemented with custom linked nodes
- `VersionTree` for branches and immutable historical nodes
- `Operation` command objects with `apply()` and `revert()` behavior
- workspace scanning and file mutation adapters
- content hashing and snapshot manifests
- an offline sync queue and conflict model
- a narrow C ABI for FFI stability

Stack push and pop are O(1). Version lookup uses indexed metadata. File I/O is asynchronous at the application boundary and must never block the UI thread.

### Flutter application

Flutter is used instead of Electron because it targets desktop and mobile from one codebase and avoids shipping a browser runtime on every platform. It owns navigation, accessibility, permissions, onboarding, settings, and visualization of the C++ state.

### Supabase

- Auth handles accounts and device sessions.
- Postgres stores workspaces, devices, branches, operations, and snapshot manifests.
- Storage stores encrypted snapshot blobs.
- Realtime can notify connected devices that new metadata exists.
- Row-level security must scope every row to an authorized workspace member.

The client may access Supabase directly for the initial release. Edge Functions are reserved for operations requiring trusted server-side validation, signed download URLs, cleanup jobs, or future multi-device merge logic.

## Sync model

Each operation has a globally unique ID, workspace ID, device ID, parent version ID, Lamport timestamp, and content hash. Devices write locally first, enqueue an upload, and reconcile remote operations by parent/version IDs. A divergent edit becomes a visible branch. Automatic destructive merging is out of scope for the first release.

## Security requirements

- Encrypt sensitive snapshot content before upload.
- Store secrets in platform secure storage.
- Use Supabase RLS and least-privilege policies.
- Validate paths against workspace roots to prevent traversal.
- Treat remote metadata as untrusted until hashes and parent links are verified.
