# Workspace and C ABI (CV-06a)

Targets: `cv_workspace` (static, `core/src/workspace`) and `chronovault` (shared library,
`core/src/capi`). Header: `chronovault/workspace/workspace.h`. The C ABI is
`chronovault/chronovault_c.h`.

`Workspace` is the engine behind the C ABI. It connects the parts built in CV-02 to CV-05:

| Piece | Role inside the workspace |
|---|---|
| `OperationEngine` (CV-02) | Applies operations and keeps the undo/redo stacks. Its `HistoryHooks` are wired to the graph and the shared Lamport clock. |
| `VersionTree` (CV-03) | One version per operation. Holds the head, branches, conflict branches and checkout. |
| `FileContentStore` + `LocalWorkspaceFs` (CV-04) | Blobs under `state_dir/store`, atomic workspace writes, path guard. |
| `SyncEngine` + `DurableOperationQueue` (CV-05) | Every local operation is queued. `IHistorySink` is implemented by the workspace. |

The ops engine and the sync engine share one `sync::LamportClock`, persisted in `state_dir/lamport`.

## Identity and the root version

- `workspace_id` is stored in `state_dir/config.json`. Pass it through
  `cv_engine_open_workspace` so all devices use the same id. Plain `cv_engine_open` reuses the
  stored id, or creates a new one for a new state dir.
- **The root version id is derived from `workspace_id`** (`root_version_id_for`: a SHA-256 based,
  version-8 UUID), and the main branch id is derived the same way. Every device of a workspace
  therefore shares the same root, so their histories can link up. With random roots, remote
  operations would never find their parent.
- The root is client-only. Following the contract, an operation applied at the root has
  `parent_version_id: null` (the server has no root row). The workspace maps null back to the derived
  root. For the sync engine, "empty history" therefore means "head is the root", so another device's
  first operation fast-forwards a device that is still at the root.
- When a state dir is new, the files already in the folder are recorded as `create` operations on
  top of the root. They become ordinary, syncable history. They are not put on the undo stack.
- Every version is hashed into a tamper-evident chain (CV-14, `docs/core/integrity.md`). Opening a
  workspace re-verifies the chain and every operation link.

## Version = operation

Every applied operation, including undo, redo and restore, creates exactly one version:
`version.id == op.version_id`, `version.operation_id == op.id`, and
`version.lamport == op.lamport`. A version's file tree is not stored. It is derived by replaying
the operations from the root along the first-parent chain (`files_at`), with an LRU-style cache
of 64 trees. The operation's own hashes decide the result: create/edit/restore set
`path = after_hash`, delete removes the path, and rename/move moves it.

Committing on a version that is not a branch head (after a checkout) uses
`VersionTree::add_version`'s branch-on-commit rule, so a new branch is created and nothing is
overwritten.

## Persistence (`state_dir`)

```
config.json         {"format":1,"workspace_id":...} or format 2 with "blob_key_id"
history.json        checkpoint {"format":1,"tree":VersionTree JSON,"operations":[...],"queue_watermark":n}
history.journal     one JSON line per mutation since the checkpoint
stacks.json         OperationEngine::serialize_stacks()
lamport             LamportClock value
store/              FileContentStore (blobs/, tmp/)
sync/               DurableOperationQueue journal
manifests/<id>.json snapshots taken with cv_snapshot
```

- Each mutation (operation, undo/redo, conflict import, branch, checkout) appends **one** journal
  line: `{"t":"state","operations":[new],"versions":[new],"branches":[all],"archived_branch_ids":[...],
  "head_version_id":..,"current_branch_id":..}`. Because one line is the unit of atomicity, an
  operation and its version can never be split by a crash.
- Every `checkpoint_every` records (default 256), and on close, the full state is written to
  `history.json` (temp file + rename) and the journal is restarted. Replay skips versions it has
  already seen, so a crash between those two steps is harmless.
- On open, a torn last line (no `\n`) is dropped and truncated. Any other unreadable line, and
  any broken hash or operation link, is `integrity_failure`: the workspace refuses to open rather
  than silently losing or trusting altered history.
- If a journal write fails, the in-memory history is reloaded from disk, so memory and disk
  never disagree.
- Own operations above `queue_watermark` are re-queued on open. That covers a crash between the
  journal write and the queue write. The queue's id/idempotency-key dedupe makes this a no-op
  otherwise.

## Behaviour of the ABI calls

| Call | Behaviour |
|---|---|
| `cv_execute` / `cv_undo` / `cv_redo` | Operation + one version. Undo and redo return `conflict` if the file no longer matches the state the operation left (changed outside the engine, by sync or by checkout), instead of overwriting newer content. |
| `cv_checkout` | Pre-scans every file it would touch. Local edits to files that are identical in both versions are carried along, like git. If a file it must change holds unrecorded local changes, or an untracked file is in the way, it returns `conflict` and changes nothing. All needed blobs must be local (`not_found` otherwise). Progress phases: `scan`, then `restore`. Cancelling during the write phase puts back the files already written and leaves head where it was. When head moves, the undo/redo stacks are cleared. |
| `cv_restore` | One recorded operation per changed file: `restore`, or `delete` for a file the version did not contain. Result `{"operation": last, "operations": [...]}` (`operations` is an additive field). Nothing to do gives `invalid_state`. Cancelling between files keeps the files already restored as recorded operations. |
| `cv_compare` | `compare_file_maps` + `fill_text_diff`. Hunks are omitted for content that isn't on this device and for files over 2 MiB. |
| `cv_snapshot` | `create_snapshot` of the current workspace with `version_id = head`, saved to `manifests/`. |
| `cv_sync_import` | `SyncEngine::import_remote`. A fast-forward becomes a version on the current branch. Divergent chains become a `conflict-<device8>-<version8>` branch (origin `conflict`) and the local head never moves. The whole chain is validated before the graph changes. |
| `cv_branch_create` | Creates the branch at `from_version_id` (or head). It does **not** switch to it. |
| `cv_workspace_info` *(new)* | Ids, paths, root, head, current branch, counts. |
| `cv_engine_open_workspace` *(new)* | Open with an explicit `workspace_id`; returns WorkspaceInfo or an error JSON. |
| `cv_verify` *(new, CV-14)* | Re-checks the graph, every operation link and the hash chain. |

The state dir may live inside the workspace (the CLI uses `<root>/.chronovault`). Its top-level
name is then left out of scans, and any operation path inside it is `path_outside_workspace`.

## Automatic capture and delta statistics

[Automatic capture](capture.md) records external file changes as ordinary
undoable operations. Start it explicitly per engine. Snapshot and sync JSON
include [per-call byte counters](sync.md#delta-statistics-cv-16). ABI v1
continues to accept the original acknowledgement array.

## Blob transfer through ABI v1

The new calls are additive. Check for the symbols when loading older libraries.
Use `cv_engine_open_workspace_encrypted` for encrypted transfers on every device.
Pass the shared workspace UUID and the same 32 random key bytes from secure storage.
The caller can wipe the key after open returns. A new encrypted state directory
records only the public key ID in its format 2 configuration. An incorrect key
or an attempt to change modes returns `crypto_error` before opening the store.
Keep older binaries away from encrypted state directories. The original open
functions create plaintext stores and keep their existing signatures.

1. Take the expected `sha256:<hex>` from an operation's `after_hash` or a
   manifest chunk. Include earlier revisions and referenced `before_hash` values
   when transferring history. A multi-chunk manifest's file hash may have no
   corresponding whole-file blob.
2. Call `cv_blob_info(engine, hash, &json)` on either device. The result
   `{"address":"<64 hex>","key_id":"cvb1:<32 hex>","present":false}`
   includes the object name even on a device missing the content. Presence
   checks only for a local file. Require an encrypted key ID for encrypted sync.
3. On the sender, `cv_blob_export(engine, hash, &json)` verifies the stored
   bytes and returns the same fields plus `blob_base64`. Upload the decoded
   bytes to `<workspace_id>/<address>`. The object is immutable. Different
   devices may generate different valid ciphertexts for the same address.
4. On the receiver, base64-encode the downloaded object and call
   `cv_blob_import(engine, hash, blob_base64, &json)` with the independently
   expected hash. It verifies before atomic publication, keeps valid duplicates,
   can repair corrupt copies, and returns BlobInfo with `present: true`.
   Neither transfer call reads the working tree or changes history.
5. Call `cv_sync_import` after importing the blobs. Fast-forwards can now
   write files if local contents still match the operation's preconditions.
   Importing a blob later makes it available for checkout or restore. It
   does not replay an already recorded operation.

Use standard padded base64 and free every JSON result with `cv_string_free`.
Missing blobs return `not_found`. Malformed hashes or base64 return
`invalid_argument`. See [the storage format](snapshot.md#encryption-boundary)
for integrity errors and key management. Run these whole-blob calls off the UI
thread and enforce download size limits in the transport.

## Known limits (tracked follow-ups)

- Whole files are still read into memory (`IWorkspaceFs` has no streaming API).
- Opening a new state dir records the existing files one by one. If that fails part way through,
  the remaining files stay untracked until they are next touched.
- A version's file tree is replayed from operations. Very long histories rely on the cache. A
  periodic per-version manifest would bound replay cost (CV-06b profiling).

## Verify

```
cmake -S . -B build -DCV_WARNINGS_AS_ERRORS=ON && cmake --build build -j && ctest --test-dir build -R "workspace|capi"
```
