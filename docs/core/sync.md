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

## Delta statistics (CV-16)

ABI v1 adds `delta_stats` to `cv_sync_pending`, `cv_sync_ack` and
`cv_sync_import`. Counters apply to one call. Repeated pending queries
describe the same queue and should never be added together.

Operation sync transfers whole-file blobs. Each create, edit or restore
whose `after_hash` differs from `before_hash` contributes its new plaintext
size to `logical_bytes_changed`. Moves, renames and deletions contribute zero.
Snapshot storage uses [individual chunks](snapshot.md#snapshot-deltas-cv-16).
Sizes come from local object metadata. Each missing size increments
`unavailable_blobs` and contributes zero bytes. These estimates are advisory.
Only blob reads and transfers authenticate content.

| Call | Scope | New and reused bytes |
|---|---|---|
| `cv_sync_pending` | All unacknowledged operations | First reference to a hash is new in this batch. Later references are reused. |
| `cv_sync_import` | Newly applied operations, including conflict branches and previously held operations now ready | Same batch rule. Skipped operations contribute nothing. |
| `cv_sync_ack` with an ID array | Newly acknowledged operations | Same batch rule. No uploaded bytes are assumed. |
| `cv_sync_ack` with receipts | Newly acknowledged operations | Each confirmed uploaded hash counts once as new. All other references count as reused. |

For actual upload accounting, send the optional object form of the acknowledgement.

```json
{
  "ids": ["aaaaaaaa-0000-4000-8000-000000000001"],
  "uploaded_hashes": ["sha256:ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"]
}
```

Use plaintext content hashes of successfully uploaded objects in this batch.
Pass an empty list if storage already had every object. Report each upload in
one batch only. `uploaded_bytes` counts stored payload bytes including CVB1
overhead, excluding base64 and network framing. Exporting an object is a local
read. Only receipts on new acknowledgements charge uploaded bytes. The original
array input remains valid. All other calls report zero uploaded bytes.

For C++ transports, provide `SyncEngineConfig::blob_sizes` and set
`PushResult::uploaded_blob` on completed uploads. `RunReport::delta_stats`
covers successful pushes and `RunReport::import.delta_stats` covers pulls.
