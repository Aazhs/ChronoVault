#pragma once
// OperationEngine: executes file operations, records immutable Operations and
// maintains the custom undo/redo stacks (CV-02). See docs/core/ops.md.

#include "chronovault/error.h"
#include "chronovault/model.h"
#include "chronovault/model_json.h"
#include "chronovault/ops/command.h"
#include "chronovault/ops/linked_stack.h"
#include "chronovault/storage.h"

#include <cstddef>
#include <cstdint>
#include <functional>
#include <mutex>
#include <optional>
#include <string>
#include <vector>

namespace chronovault {

/// Stack element. `op` is the original operation. For redo entries,
/// `inverse_operation_id` is the id of the undo operation that produced the
/// entry (used as reverts_operation_id when redone).
struct StackEntry {
    Operation op;
    std::optional<std::string> inverse_operation_id;
};

/// Distinct types so an undo stack cannot be passed where a redo stack is expected.
class UndoStack final : public LinkedStack<StackEntry> {
public:
    using LinkedStack<StackEntry>::LinkedStack;
};
class RedoStack final : public LinkedStack<StackEntry> {
public:
    using LinkedStack<StackEntry>::LinkedStack;
};

/// Integration points with the version graph / sync queue (CV-03, CV-05).
/// Any member may be left empty; defaults:
///   head_version     -> no head (parent_version_id = null)
///   next_lamport     -> engine-local counter 1, 2, 3, ...
///   on_applied       -> no-op
///   content_hash_at  -> ErrorCode::unsupported (restore unavailable)
/// Hooks run while the engine lock is held and must not call back into the engine.
struct HistoryHooks {
    std::function<std::optional<std::string>()> head_version;
    std::function<std::uint64_t()> next_lamport;
    std::function<Status(const Operation&)> on_applied;
    std::function<Result<std::optional<std::string>>(const std::string& version_id, const std::string& path)>
        content_hash_at;
};

struct EngineOptions {
    /// Max entries per stack; 0 = unbounded. The oldest entry is dropped first.
    std::size_t stack_capacity = 0;
};

struct OperationSummary {
    std::string id;
    OperationKind kind = OperationKind::create;
    std::string path;
    std::optional<std::string> new_path;
    std::string created_at;
};

/// Snapshot of both stacks, top of stack first (matches StackState JSON).
struct StackState {
    std::vector<OperationSummary> undo;
    std::vector<OperationSummary> redo;
    bool can_undo = false;
    bool can_redo = false;
};

OperationSummary summarize(const Operation& op);
Json to_json(const OperationSummary& s);
Json to_json(const StackState& s);

class OperationEngine {
public:
    /// `fs` and `store` must outlive the engine.
    OperationEngine(IWorkspaceFs& fs, IContentStore& store, std::string workspace_id, std::string device_id,
                    HistoryHooks hooks = {}, EngineOptions options = {});

    /// Validates, applies and records `request`. On success the operation is
    /// pushed on the undo stack and the redo stack is cleared. On any failure
    /// (including on_applied) the workspace is left unchanged.
    Result<Operation> execute(const OperationRequest& request);

    /// Pops the undo stack and applies its inverse as a new Operation with
    /// reverts_operation_id = undone id; the original moves to the redo stack.
    /// Empty stack -> stack_underflow. If the workspace no longer matches the
    /// state the operation produced (the file was changed outside the engine,
    /// by a sync import or a checkout), undo refuses with `conflict` instead of
    /// overwriting newer content. On failure both stacks are unchanged.
    Result<Operation> undo();

    /// Pops the redo stack and re-applies it as a new Operation with
    /// reverts_operation_id = id of the inverse op; the original moves back
    /// to the undo stack. Empty stack -> stack_underflow. Like undo, refuses
    /// with `conflict` if the workspace no longer matches the state the
    /// operation was originally applied to.
    Result<Operation> redo();

    /// Empties both stacks (history is untouched). Used when head moves to an
    /// unrelated version (checkout), where stale entries no longer apply.
    void clear_stacks();

    bool can_undo() const;
    bool can_redo() const;
    std::size_t undo_size() const;
    std::size_t redo_size() const;
    StackState stack_state() const;

    /// {"version":1,"lamport":N,"undo":[...],"redo":[...]} (top first).
    Json serialize_stacks() const;
    /// Replaces both stacks. Malformed input -> serialization_error and the
    /// current stacks are left untouched.
    Status load_stacks(const Json& json);

private:
    friend class Workspace;
    /// A watcher observed an already-applied change. Never write or roll
    /// back the user's file when recording it, even if journaling fails.
    Status record_external(const std::string& path, std::optional<std::string> before,
                           std::optional<std::string> after);
    void stamp(Operation& op);
    Result<Operation> finish(Command& cmd, std::optional<std::string> restore_from,
                             std::optional<std::string> reverts_id);
    Result<std::unique_ptr<Command>> build_inverse(const Operation& op) const;
    Result<std::unique_ptr<Command>> build_reapply(const Operation& op) const;
    Result<Bytes> blob(const std::optional<std::string>& hash) const;
    /// conflict unless the workspace holds exactly the state `op` produced
    /// (`after` = true) or the state it was applied to (`after` = false).
    Status require_state(const Operation& op, bool after) const;

    IWorkspaceFs& fs_;
    IContentStore& store_;
    std::string workspace_id_;
    std::string device_id_;
    HistoryHooks hooks_;
    mutable std::mutex mu_;
    std::uint64_t local_lamport_ = 0;
    UndoStack undo_;
    RedoStack redo_;
};

} // namespace chronovault
