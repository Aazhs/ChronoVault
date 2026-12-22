# Automatic file capture (CV-18)

Capture is disabled until the host calls `cv_capture_start`. An engine owns one
worker scoped to the selected workspace. It records external creates, edits
and deletes through the operation engine, including the normal Lamport clock,
hash chain, undo and redo stacks, durable history and pending sync queue.
It never rewrites the observed file. Undo and redo retain their existing
checks against newer changes.

## Host lifecycle

| ABI v1 call | Effect |
|---|---|
| `cv_capture_start(engine, options_json, &json)` | Start the worker. Pass NULL or `{}` for defaults. A second start returns `invalid_state`. |
| `cv_capture_status(engine, &json)` | Read worker state and counters. Safe before start. |
| `cv_capture_pause(engine, &json)` | Wait for the current poll to finish, retain pending paths and suspend scans. |
| `cv_capture_resume(engine, &json)` | Continue with a full scan, including files saved during the pause. |
| `cv_capture_stop(engine, &json)` | Stop, join and discard pending events. Returns final counters. Safe to repeat. |

Closing the engine also joins its worker. Pause and resume require a started
worker. Like other blocking core calls, use these functions off the UI thread
and free each result via `cv_string_free`. Avoid re-entering the engine from
log or progress callbacks.

Each call returns a CaptureStatus object. `running` stays true while paused.
`pending` counts coalesced paths awaiting processing. `captured` counts
operations, `skipped` counts excluded events or files that reached processing,
and `errors` counts watcher or per-file errors. If present, `last_error`
contains the most recent error code and message. A new start resets counters.

| Option | Default | Meaning |
|---|---:|---|
| `poll_interval_ms` | 1000 | Wait between directory scans, at least 10 ms |
| `debounce_ms` | 500 | Quiet period per path, zero allowed |
| `rescan_interval_ms` | 60000 | Recheck content even when size and modification time match |
| `max_file_bytes` | 33554432 | Skip larger files, checked before allocating the read buffer |
| `max_files_per_poll` | 64 | Maximum number of due paths processed per pass, new edits before background checks, then oldest deadlines first |

Use unsigned integers. Limits must be positive. Intervals are capped at one
day. The rescan interval must exceed the debounce time and be at least the
poll interval. On mobile, increase the polling interval and lower the two
limits for the device budget. Pause when the app enters the background and
resume in the foreground. This worker cannot run while the OS suspends the app.

## Watcher and capture rules

`IWorkspaceWatcher` in `chronovault/workspace/watcher.h` returns relative path
hints. The portable default tracks file size and modification time using the
workspace filesystem. Each metadata pass traverses the selected tree.
Initial, periodic and resume scans also schedule unchanged files for content
verification. A periodic check preserves an existing debounce deadline.
A real change restarts the quiet period. A burst ending in an atomic save
produces the final observed contents. Saves that occur entirely between
polls may coalesce. A rename is captured as a delete and a create.

The watcher skips symlinks, the private state directory, `.chronovault`,
`.DS_Store`, `.cvtmp-*`, editor backups, swap files, and temporary or partial
downloads. Fresh imports and watcher scans also skip Git metadata and common build and dependency directories. The capture layer validates paths again and checks against the
current head. Engine writes that already match history produce no operation.
A missing file triggers deletion only after a removal event for a previously
observed file. A missing historical blob prevents an undoable edit or deletion
and the path is skipped. A new session cannot infer deletions that happened
while it was stopped.

For deterministic C++ tests, inject a watcher into `AutoCapture` and drive
`poll(steady_clock::time_point)` manually. The workspace must outlive the
capture object. The C ABI uses `start()` for background polling.

```sh
cmake -S . -B build -DCV_WARNINGS_AS_ERRORS=ON
cmake --build build --target test_workspace test_capi
ctest --test-dir build -R 'workspace|capi' --output-on-failure
```
