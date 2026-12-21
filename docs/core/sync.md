# Offline sync engine (CV-05)

Headers: `core/include/chronovault/sync/`, target `cv_sync`, namespace `chronovault::sync`.
Depends only on `cv_foundation`; the version graph is reached through `IHistorySink`, the
network through `ISyncTransport`.

## Components

| Piece | Purpose |
|---|---|
| `LamportClock` | `tick()` for local events, `observe(r)` = `max(local, r) + 1`; mutex-protected; `open(file)` persists the value. |
| `OperationQueue` | Hand-written doubly linked FIFO list plus hash indexes by operation id and idempotency key. enqueue/peek/dequeue/find/state change/remove are O(1). Duplicate id or key = no-op. |
| `DurableOperationQueue` | `OperationQueue` + JSON-lines journal in the state dir. |
| `RetryPolicy` | Exponential backoff, full jitter, `max_attempts`; injectable `IClock` and RNG seed. |
| `ISyncTransport` | `push(batch)` -> per-op `accepted/duplicate/rejected`; `pull(cursor)` -> `{operations,next_cursor}`. |
| `MockSyncServer` / `MockSyncTransport` | In-memory server shared by simulated devices; offline, fail-N, lost response, reverse order. |
| `SyncEngine` | `enqueue`, `run_once`, `import_remote`, `pending`, `ack`, `retry_failed`. |

## Queue record state machine

```
            enqueue
               v
 +-------> pending --(run_once picks it, due)--> in_flight
 |            ^                                     |
 |            +-- transport_error, attempts < max --+  (next_attempt_at = now + jitter)
 |                                                  |
 | retry_failed()                                   +-- accepted | duplicate --> acked
 +------- failed <-- non-retryable error, or attempts == max_attempts
```

* `failed` records are never dropped; they stay in `pending()` until `retry_failed()`.
* Only `transport_error` is retryable. `integrity_failure`, `invalid_argument`, ... fail at once.
* Order is preserved: `run_once` stops at the first record that is failed, in flight or not yet due,
  so a later operation is never pushed ahead of an earlier one.
* `duplicate` means the server already has the idempotency key (e.g. the response was lost): acked.
* `in_flight` is memory only; after a crash it is `pending` again.
* Echo of an own operation in a pull acks it if still queued.
* `acked` records are purged from memory and journal on compaction.

Backoff for attempt n (n >= 1): delay uniform in `[0, min(max_delay, base * 2^(n-1))]`.

## Journal (`<state_dir>/sync_queue.journal`)

One JSON object per line, each terminated by `\n`, fsynced before the call returns:

```
{"t":"enqueue","op":<Operation>}
{"t":"attempt","id":"..","state":"pending|failed","attempts":n,"next_attempt_at":<ms>,"error":".."}
{"t":"ack","id":".."}
{"t":"cursor","v":".."}
```

Replay on open applies records in order. A final line without `\n` (torn write) is ignored with a
warning and truncated; unparsable complete lines are skipped with a warning. Compaction rewrites a
journal with only live records (`.tmp` + fsync + rename + dir fsync) and runs automatically when acked
records reach `compact_min_acked` and outnumber live ones, or on `compact()`.

## Remote import and conflict rules

`import_remote(ops)`:

1. Any op whose `workspace_id` differs -> `invalid_argument`, nothing imported. (`run_once` instead
   drops such ops from a pulled batch and counts `dropped_remote`.)
2. Every op: `lamport.observe(op.lamport)`.
3. Skipped: own-device echoes, known op id / idempotency key, versions the sink already has.
4. Remaining ops (plus previously held ones) are processed until no progress, in arrival order:
   * parent unknown (not in sink, not in a conflict group being built) -> **held**, counted as
     `skipped`, retried on every later import (child-before-parent / out-of-order delivery);
   * parent == local head (or no parent and empty history) -> `apply_remote` (fast-forward);
   * parent known but != head (local diverged) -> never auto-merged. The op starts a group; ops whose
     parent is in a group extend it. After the pass each group becomes one
     `create_conflict_branch(base_version_id, chain)` (origin `conflict`). Local head is untouched.
   * parentless op on non-empty history -> group with `base_version_id == ""`.
5. Result `{"imported","skipped","conflict_branches":[Branch...]}`; `imported` counts applied ops plus
   ops placed on conflict branches.

Failures of the sink put all unprocessed ops back into the holding set and return the error.
The persisted pull cursor only advances while the holding set is empty, so after a restart held
operations are pulled again and deduped via `IHistorySink::has_version`.
The holding set itself is memory-only.

## Thread safety

Queue, durable queue, Lamport clock and engine are internally synchronized. `run_once` calls are
serialized; `import_remote` holds the import lock while calling the sink, so sink methods must not
call back into the engine.
