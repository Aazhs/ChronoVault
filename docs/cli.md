# `cv` command-line tool (CV-17)

`cv` is a small CLI for ChronoVault. It links **only** the public C ABI (`chronovault_c.h`)
through the `chronovault` shared library, which is the same boundary Flutter uses through Dart
FFI. That makes it the ABI's first real consumer, a test harness, and a demo tool that needs no UI.

Source: `core/tools/cv/main.cpp`. It is built by default (`-DCV_BUILD_CLI=OFF` turns it off) into
`build/bin/cv`, next to `libchronovault`.

## Layout

`cv` works on a folder (the current directory, or `-C <dir>`). It keeps its state in
`<folder>/.chronovault/`, which is hidden from scans and operations. The device id is created
once and stored in `.chronovault/device_id`. The C ABI expects the host to persist it.

## Commands

| Command | ABI calls | Notes |
|---|---|---|
| `cv init [--workspace-id <uuid>]` | `cv_engine_open_workspace` | Existing files are recorded as `create` operations. Give the same `--workspace-id` on every device that shares the workspace. |
| `cv status` | `cv_workspace_info`, `cv_stack_state`, `cv_history` | Head, branch, detached state, undo/redo depth, sync queue size. |
| `cv exec create\|edit <path> (--text <s>\|--file <f>)` | `cv_execute` | |
| `cv exec rename\|move <path> <new-path>` / `cv exec delete <path>` | `cv_execute` | |
| `cv undo` / `cv redo` | `cv_undo` / `cv_redo` | Recorded as new versions (labels `undo: ...`, `redo: ...`). |
| `cv log` | `cv_history` | Newest first, with HEAD and branch markers. |
| `cv branch [<name> [--from <rev>]]` | `cv_history`, `cv_branch_create` | Lists branches, or creates one. Creating does not switch. Conflict branches are marked `[conflict]`. |
| `cv checkout <rev>` | `cv_checkout` | Refuses (exit 10) if it would overwrite unrecorded changes. |
| `cv diff <rev-a> [<rev-b>]` | `cv_compare` | Unified-style hunks. `rev-b` defaults to HEAD. |
| `cv restore <rev> [<path>]` | `cv_restore` | One recorded operation per file. |
| `cv snapshot` | `cv_snapshot` | Chunked, deduplicated manifest. |
| `cv sync --mock <dir>` | `cv_sync_pending`, `cv_sync_ack`, `cv_sync_import` | `<dir>/operations.jsonl` acts as the server (append-only, deduped by idempotency key). It follows the same push/ack/pull steps the Supabase client will use. |
| `cv verify` | `cv_verify` | Graph invariants plus the tamper-evident hash chain (CV-14). |
| `cv info` | `cv_workspace_info` | Raw JSON. |

`<rev>` is `HEAD`, a branch name, or a version id (any unique prefix of 4+ characters). It can be
followed by `~<n>` to go back `n` first-parent steps (`HEAD~1`, `main~3`).

`--json` (before the command) prints the ABI's JSON result. Errors are then
`{"error":{"code","message"}}`.

Ctrl+C cancels a long checkout, restore or snapshot through a `cv_cancel_token`.

## Exit codes

`0` on success. Otherwise the `cv_status` code from `contracts/error_codes.md` (for example
`2` not_found, `7` stack_underflow, `10` conflict, `6` integrity_failure), or `64` for a usage error.

## Two-device demo

```sh
mkdir a b
cv -C a init --workspace-id 11111111-2222-4333-8444-555555555555
cv -C a exec create notes.md --text "hello"
cv -C a sync --mock server              # push
cv -C b init --workspace-id 11111111-2222-4333-8444-555555555555
cv -C b sync --mock server              # pull: same head as a
cv -C a exec edit notes.md --text "from a"
cv -C b exec create b.md --text "from b"
cv -C a sync --mock server
cv -C b sync --mock server              # "divergent history kept on branch conflict-..."
cv -C b branch
cv -C b verify
```

Note: `cv sync --mock` transfers history (operations), not file content. The C ABI has no blob
transfer yet (see `docs/core/workspace.md`). After a pull, the other device's versions show up in
`log`, `branch` and `diff` metadata, but its file bytes are not downloaded.

## Tests

`ctest -R cli_e2e` runs `core/tools/cv/tests/cli_e2e.cmake` (portable `cmake -P`). It covers
init/adopt, every operation kind, undo/redo, log, diff, branch, a checkout blocked by a dirty
file, checkout, restore, snapshot, verify, two-device sync with a conflict branch, and the exit
codes and JSON errors.
