/*
 * ChronoVault stable C ABI (frozen at M1, version 1).
 *
 * This is the only interface Flutter (Dart FFI) uses. Rules:
 *  - Only extend compatibly: never change a signature, never renumber a code.
 *  - All strings are UTF-8, NUL-terminated.
 *  - Structured data crosses the boundary as JSON (schemas in contracts/).
 *  - Every `char** out_json` result is owned by the caller and released with
 *    cv_string_free(). On error *out_json is set to an error JSON object:
 *        {"error":{"code":"stack_underflow","message":"..."}}
 *  - Functions are thread-safe per engine (internally serialized), but
 *    long-running calls (scan/restore/snapshot) block the calling thread:
 *    callers must invoke them off the UI isolate.
 *  - Never throws across the boundary.
 */
#ifndef CHRONOVAULT_C_H
#define CHRONOVAULT_C_H

#include <stdint.h>

#if defined(_WIN32)
#  if defined(CV_BUILDING_SHARED)
#    define CV_API __declspec(dllexport)
#  elif defined(CV_USING_SHARED)
#    define CV_API __declspec(dllimport)
#  else
#    define CV_API
#  endif
#else
#  define CV_API __attribute__((visibility("default")))
#endif

#ifdef __cplusplus
extern "C" {
#endif

#define CV_ABI_VERSION 1

/* Status codes. Must match chronovault::ErrorCode and contracts/error_codes.md. */
typedef int32_t cv_status;
#define CV_OK 0
#define CV_ERR_INVALID_ARGUMENT 1
#define CV_ERR_NOT_FOUND 2
#define CV_ERR_ALREADY_EXISTS 3
#define CV_ERR_IO 4
#define CV_ERR_PATH_OUTSIDE_WORKSPACE 5
#define CV_ERR_INTEGRITY 6
#define CV_ERR_STACK_UNDERFLOW 7
#define CV_ERR_INVALID_STATE 8
#define CV_ERR_CYCLE_DETECTED 9
#define CV_ERR_CONFLICT 10
#define CV_ERR_CANCELLED 11
#define CV_ERR_SERIALIZATION 12
#define CV_ERR_UNSUPPORTED 13
#define CV_ERR_TRANSPORT 14
#define CV_ERR_CRYPTO 15
#define CV_ERR_INTERNAL 99

typedef struct cv_engine cv_engine;
typedef struct cv_cancel_token cv_cancel_token;

/* Progress callback for long operations. `phase` is a short ASCII tag such as
 * "scan", "hash", "restore". `done`/`total` are units of work (total may be 0
 * when unknown). Called on the thread that invoked the long operation. */
typedef void (*cv_progress_fn)(void* user_data, const char* phase, uint64_t done, uint64_t total);

/* ---- Library ---------------------------------------------------------- */
CV_API int32_t cv_abi_version(void);
CV_API const char* cv_status_name(cv_status status); /* static string, do not free */
CV_API void cv_string_free(char* str);

/* ---- Cancellation ----------------------------------------------------- */
CV_API cv_cancel_token* cv_cancel_token_new(void);
CV_API void cv_cancel_token_cancel(cv_cancel_token* token); /* thread-safe */
CV_API void cv_cancel_token_free(cv_cancel_token* token);

/* ---- Engine lifecycle ------------------------------------------------- */
/* workspace_root: user-selected directory; every path is validated against it.
 * state_dir: private directory for history, blobs and the sync queue.
 * device_id: UUID string identifying this device (persisted by the host). */
CV_API cv_status cv_engine_open(const char* workspace_root, const char* state_dir,
                                const char* device_id, cv_engine** out_engine);
CV_API void cv_engine_close(cv_engine* engine);

/* Added in CV-06 (compatible extension, CV_ABI_VERSION stays 1).
 * Like cv_engine_open, but binds the state dir to `workspace_id` (UUID shared
 * by every device of the workspace; NULL/"" = reuse the stored id, or create
 * one for a new state dir). A state dir already bound to another workspace is
 * CV_ERR_INVALID_ARGUMENT. On a new state dir, files already in the workspace
 * are recorded as `create` operations. out_json (may be NULL) receives
 * WorkspaceInfo (see cv_workspace_info) on success or an error JSON. */
CV_API cv_status cv_engine_open_workspace(const char* workspace_root, const char* state_dir,
                                          const char* device_id, const char* workspace_id,
                                          cv_engine** out_engine, char** out_json);
/* Like cv_engine_open_workspace, with encrypted blobs (CV-15). Supply a
 * random 32-byte workspace key from secure storage, borrowed for this call.
 * The host owns and clears it. A wrong key or switching an existing state
 * directory between encrypted and plaintext modes returns CV_ERR_CRYPTO. */
CV_API cv_status cv_engine_open_workspace_encrypted(
    const char* workspace_root, const char* state_dir, const char* device_id, const char* workspace_id,
    const uint8_t* key, uint32_t key_size, cv_engine** out_engine, char** out_json);

/* Result: WorkspaceInfo {"abi_version","workspace_id","device_id","workspace_root",
 * "state_dir","root_version_id","head","current_branch","version_count","pending_count"} */
CV_API cv_status cv_workspace_info(cv_engine* engine, char** out_json);

/* ---- Operations / undo / redo (CV-02) --------------------------------- */
/* operation_json: contracts/operation.schema.json "OperationRequest".
 * Result: {"operation": Operation, "stacks": StackState} */
CV_API cv_status cv_execute(cv_engine* engine, const char* operation_json, char** out_json);
/* Result: {"operation": Operation (the one undone/redone), "stacks": StackState} */
CV_API cv_status cv_undo(cv_engine* engine, char** out_json);
CV_API cv_status cv_redo(cv_engine* engine, char** out_json);
/* Result: StackState {"undo":[OperationSummary...],"redo":[...]} top first */
CV_API cv_status cv_stack_state(cv_engine* engine, char** out_json);

/* ---- Version graph (CV-03) -------------------------------------------- */
/* Result: {"head": VersionId, "current_branch": BranchId,
 *          "branches":[Branch...], "versions":[Version...]} */
CV_API cv_status cv_history(cv_engine* engine, char** out_json);
/* Creates branch `name` at version `from_version_id` (NULL = head). Result: Branch */
CV_API cv_status cv_branch_create(cv_engine* engine, const char* name,
                                  const char* from_version_id, char** out_json);
/* Moves head to version (workspace files are restored). Result: {"head":..} */
CV_API cv_status cv_checkout(cv_engine* engine, const char* version_id,
                             cv_cancel_token* cancel, cv_progress_fn progress,
                             void* user_data, char** out_json);
/* Result: VersionComparison (contracts/operation.schema.json) */
CV_API cv_status cv_compare(cv_engine* engine, const char* version_a,
                            const char* version_b, char** out_json);
/* Restores `path` (NULL = whole workspace) as it was in version_id, recorded as
 * new operations (never destroys history). Each changed file is one operation
 * (restore, or delete when the file is absent from that version).
 * Result: {"operation": Operation (the last one), "operations": [Operation...]}.
 * Nothing to change -> CV_ERR_INVALID_STATE. */
CV_API cv_status cv_restore(cv_engine* engine, const char* version_id, const char* path,
                            cv_cancel_token* cancel, cv_progress_fn progress,
                            void* user_data, char** out_json);

/* ---- Snapshots (CV-04) ------------------------------------------------ */
/* Scans the workspace and records a snapshot manifest. Result: SnapshotManifest including delta_stats. */
CV_API cv_status cv_snapshot(cv_engine* engine, cv_cancel_token* cancel,
                             cv_progress_fn progress, void* user_data, char** out_json);

/* ---- Automatic capture (CV-18, opt-in) -------------------------------- */
/* Start a worker scoped to this engine's root. options_json may be NULL for
 * defaults or a JSON object with poll_interval_ms, debounce_ms, rescan_interval_ms,
 * max_file_bytes and max_files_per_poll. All calls return CaptureStatus.
 * Pause keeps pending changes. Resume rescans. Stop and close join the worker. */
CV_API cv_status cv_capture_start(cv_engine* engine, const char* options_json, char** out_json);
CV_API cv_status cv_capture_pause(cv_engine* engine, char** out_json);
CV_API cv_status cv_capture_resume(cv_engine* engine, char** out_json);
CV_API cv_status cv_capture_stop(cv_engine* engine, char** out_json);
CV_API cv_status cv_capture_status(cv_engine* engine, char** out_json);

/* ---- Blob transfer (CV-15) -------------------------------------------- */
/* hash: expected plaintext "sha256:<64 lowercase hex>" from an operation
 * or snapshot chunk. These calls never read or modify the working tree.
 * Result: BlobInfo {"address":<64 hex>,"key_id":string,"present":bool}.
 * The remote address is available even before a blob has been downloaded. */
CV_API cv_status cv_blob_info(cv_engine* engine, const char* hash, char** out_json);
/* Result: BlobInfo plus "blob_base64", the verified stored bytes. These are
 * PLAINTEXT unless opened with cv_engine_open_workspace_encrypted. */
CV_API cv_status cv_blob_export(cv_engine* engine, const char* hash, char** out_json);
/* Authenticate and verify before publishing. Import the needed blobs BEFORE
 * cv_sync_import to materialize a remote fast-forward. Result: BlobInfo. */
CV_API cv_status cv_blob_import(cv_engine* engine, const char* hash, const char* blob_base64, char** out_json);

/* ---- Sync (CV-05) ----------------------------------------------------- */
/* Snapshot and sync results include delta_stats (CV-16). See operation.schema.json.
 * Result: {"pending":[QueuedOperation...],"delta_stats":DeltaStats} */
CV_API cv_status cv_sync_pending(cv_engine* engine, char** out_json);
/* Marks queued operations acknowledged by the server. ids_json: ["uuid",...]
 * or {"ids":[...],"uploaded_hashes":[...]} with the plaintext content hashes
 * of objects the host uploaded. Result: {"acked":n,"delta_stats":DeltaStats}. */
CV_API cv_status cv_sync_ack(cv_engine* engine, const char* ids_json, char** out_json);
/* Imports remote operations: [Operation...]. Divergent ones become branches.
 * Result: {"imported":n,"skipped":n,"conflict_branches":[Branch...],"delta_stats":DeltaStats} */
CV_API cv_status cv_sync_import(cv_engine* engine, const char* operations_json, char** out_json);

/* ---- Integrity (CV-14) ------------------------------------------------ */
/* Re-verifies the whole history: graph invariants, operation/version links and
 * the tamper-evident version hash chain. Result: {"ok":true,"versions":n,
 * "operations":n}; a broken chain is CV_ERR_INTEGRITY with the first problem. */
CV_API cv_status cv_verify(cv_engine* engine, char** out_json);

/* ---- Diagnostics ------------------------------------------------------ */
/* Installs a log sink (NULL disables). level: 0 trace .. 4 error. */
typedef void (*cv_log_fn)(void* user_data, int32_t level, const char* component, const char* message);
CV_API void cv_set_log_sink(cv_log_fn sink, void* user_data, int32_t min_level);

#ifdef __cplusplus
} /* extern "C" */
#endif

#endif /* CHRONOVAULT_C_H */
