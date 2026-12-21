#pragma once
// Workspace (CV-06): the engine behind the C ABI. Wires the operation engine
// (CV-02), the version graph (CV-03), the snapshot/content store (CV-04) and
// the offline sync engine (CV-05) into one object with crash-safe
// persistence. See docs/core/workspace.md.
//
// Thread safety: every public method takes one internal mutex, so a Workspace
// may be shared between threads. Long operations (checkout, restore,
// snapshot) hold the lock for their whole duration and should be called off
// the UI thread; they honour LongOpContext cancellation.

#include "chronovault/cancel.h"
#include "chronovault/error.h"
#include "chronovault/graph/version_tree.h"
#include "chronovault/model.h"
#include "chronovault/model_json.h"
#include "chronovault/ops/engine.h"
#include "chronovault/snapshot/file_content_store.h"
#include "chronovault/snapshot/manifest.h"
#include "chronovault/sync/engine.h"

#include <cstdint>
#include <filesystem>
#include <map>
#include <memory>
#include <optional>
#include <span>
#include <string>
#include <unordered_set>
#include <vector>

namespace chronovault {

class AutoCapture;
class LocalWorkspaceFs;
struct WatchEvent;

struct WorkspaceOptions {
    std::filesystem::path root;       // user-selected workspace directory (must exist)
    std::filesystem::path state_dir;  // private state; created if missing (may live inside root)
    std::string device_id;            // UUID persisted by the host
    /// UUID shared by every device of the workspace. Empty: reuse the id stored
    /// in state_dir, or generate one for a brand-new state dir. Supplying an id
    /// that differs from the stored one is invalid_argument.
    std::string workspace_id;
    std::size_t stack_capacity = 1000;  // per undo/redo stack; 0 = unbounded
    /// Journal records written before the history is compacted into a checkpoint.
    std::size_t checkpoint_every = 256;
    bool fsync = true;
};

/// path -> content hash of one version's file tree.
using FileMap = std::map<std::string, std::string>;

/// Result of a whole-workspace or single-file restore: one recorded operation
/// per changed file (never zero; "nothing to restore" is invalid_state).
struct RestoreResult {
    std::vector<Operation> operations;
};

struct VerifyReport {
    std::size_t versions = 0;
    std::size_t operations = 0;
};

class Workspace : private sync::IHistorySink {
public:
    /// Opens (or initializes) a workspace. A new state dir gets a root version
    /// whose id is derived from workspace_id (identical on every device), and
    /// files already present in `root` are recorded as `create` operations on
    /// top of it so they become ordinary, syncable history.
    /// Pass a random 32-byte key to enable encrypted blobs. The key is
    /// borrowed only during open. State directories cannot switch modes.
    static Result<std::unique_ptr<Workspace>> open(
        const WorkspaceOptions& options, std::optional<std::span<const std::uint8_t>> key = std::nullopt);
    ~Workspace() override;
    Workspace(const Workspace&) = delete;
    Workspace& operator=(const Workspace&) = delete;

    /// Writes a history checkpoint. Also done by the destructor (best effort).
    Status flush();

    const std::string& workspace_id() const noexcept { return workspace_id_; }
    const std::string& device_id() const noexcept { return device_id_; }
    const std::filesystem::path& root() const noexcept { return root_; }
    const std::filesystem::path& state_dir() const noexcept { return state_dir_; }

    // ---- operations / undo / redo (cv_execute, cv_undo, cv_redo) ---------
    Result<Operation> execute(const OperationRequest& request);
    Result<Operation> undo();
    Result<Operation> redo();
    StackState stack_state() const;

    // ---- history (cv_history, cv_branch_create, cv_checkout, cv_compare) -
    /// {"head","current_branch","branches":[active],"versions":[all]}
    Json history_json() const;
    Result<Branch> create_branch(const std::string& name, const std::string& from_version_id);
    /// Restores the workspace files to `version_id` and moves head there.
    /// Refuses with `conflict` (changing nothing) if a file it would touch has
    /// unrecorded local changes. Clears the undo/redo stacks. Cancellation is
    /// honoured during the scan; if it arrives while files are being written,
    /// the files already written are put back and head does not move.
    Result<std::string> checkout(const std::string& version_id, const LongOpContext& ctx = {});
    /// VersionComparison JSON (schema) with line diffs where content is local.
    Result<Json> compare(const std::string& version_a, const std::string& version_b) const;
    /// Restores `path` (nullopt = every file) as it was in `version_id`. Each
    /// changed file becomes its own recorded operation (restore, or delete for
    /// a file absent from that version), so history is never destroyed.
    Result<RestoreResult> restore(const std::string& version_id, const std::optional<std::string>& path,
                                  const LongOpContext& ctx = {});

    // ---- snapshots (cv_snapshot) -----------------------------------------
    /// Chunked, deduplicated manifest of the current workspace (version_id =
    /// head), persisted under state_dir/manifests/.
    Result<SnapshotManifest> snapshot(const LongOpContext& ctx = {});

    // ---- transfer by plaintext content hash (no working tree access) -----
    Result<BlobInfo> blob_info(std::string_view hash) const;
    Result<Bytes> export_blob(std::string_view hash) const;
    Status import_blob(std::string_view hash, const Bytes& blob);

    // ---- sync (cv_sync_pending, cv_sync_ack, cv_sync_import) --------------
    std::vector<sync::QueuedOperation> sync_pending(DeltaStats* stats = nullptr) const;
    Result<std::size_t> sync_ack(const std::vector<std::string>& ids, DeltaStats* stats = nullptr,
                                 const std::unordered_set<std::string>* uploaded_hashes = nullptr);
    Result<sync::ImportResult> sync_import(std::vector<Operation> ops);

    // ---- inspection --------------------------------------------------------
    /// File tree of a version, derived from the operation log.
    Result<FileMap> files_at(const std::string& version_id) const;
    Result<Operation> operation(const std::string& operation_id) const;
    std::string head_version_id() const;
    std::size_t version_count() const;
    /// Re-checks every history invariant: graph shape, operation/version
    /// linkage and (CV-14) the tamper-evident hash chain. integrity_failure on
    /// the first problem.
    Result<VerifyReport> verify() const;

private:
    friend class AutoCapture;
    const LocalWorkspaceFs& watch_fs() const;
    enum class CaptureResult { unchanged, recorded, skipped, retry };
    Result<CaptureResult> capture_change(const WatchEvent& event, std::uint64_t max_file_bytes);

    struct Impl;
    explicit Workspace(std::unique_ptr<Impl> impl);

    // IHistorySink (called by the sync engine with the workspace lock held).
    bool has_version(const std::string& version_id) const override;
    std::optional<std::string> head_version() const override;
    Status apply_remote(const Operation& op) override;
    Result<Branch> create_conflict_branch(const std::string& base_version_id,
                                          const std::vector<Operation>& divergent_ops) override;

    std::unique_ptr<Impl> impl_;
    std::string workspace_id_;
    std::string device_id_;
    std::filesystem::path root_;
    std::filesystem::path state_dir_;
};

/// The root version id every device derives for `workspace_id`.
std::string root_version_id_for(const std::string& workspace_id);

} // namespace chronovault
