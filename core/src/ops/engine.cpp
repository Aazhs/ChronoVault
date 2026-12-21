#include "chronovault/ops/engine.h"

#include "chronovault/path_guard.h"
#include "chronovault/sha256.h"
#include "chronovault/uuid.h"

#include <algorithm>

namespace chronovault {

OperationSummary summarize(const Operation& op) {
    return OperationSummary{op.id, op.kind, op.path, op.new_path, op.created_at};
}

Json to_json(const OperationSummary& s) {
    Json j = {{"id", s.id}, {"kind", std::string(to_string(s.kind))}, {"path", s.path}, {"created_at", s.created_at}};
    if (s.new_path) j["new_path"] = *s.new_path;
    return j;
}

Json to_json(const StackState& s) {
    Json undo = Json::array();
    Json redo = Json::array();
    for (const auto& e : s.undo) undo.push_back(to_json(e));
    for (const auto& e : s.redo) redo.push_back(to_json(e));
    return Json{{"undo", undo}, {"redo", redo}, {"can_undo", s.can_undo}, {"can_redo", s.can_redo}};
}

OperationEngine::OperationEngine(IWorkspaceFs& fs, IContentStore& store, std::string workspace_id,
                                 std::string device_id, HistoryHooks hooks, EngineOptions options)
    : fs_(fs),
      store_(store),
      workspace_id_(std::move(workspace_id)),
      device_id_(std::move(device_id)),
      hooks_(std::move(hooks)),
      undo_(options.stack_capacity),
      redo_(options.stack_capacity) {}

Result<Bytes> OperationEngine::blob(const std::optional<std::string>& hash) const {
    if (!hash) return Result<Bytes>(ErrorCode::invalid_state, "operation has no recorded content hash");
    return store_.get(*hash);
}

namespace {

/// Content hash of `path` in the workspace, nullopt if absent.
Result<std::optional<std::string>> current_hash(const IWorkspaceFs& fs, const std::string& path) {
    if (!fs.exists(path)) return std::optional<std::string>{};
    auto bytes = fs.read(path);
    CV_RETURN_IF_ERROR(bytes);
    return std::optional<std::string>(content_hash(std::span<const std::uint8_t>(bytes->data(), bytes->size())));
}

} // namespace

Status OperationEngine::require_state(const Operation& op, bool after) const {
    auto mismatch = [&](const std::string& path) {
        return Status(ErrorCode::conflict,
                      std::string(after ? "undo" : "redo") + " would overwrite newer content: " + path +
                          " changed since the operation was recorded");
    };
    auto expect = [&](const std::string& path, const std::optional<std::string>& hash) -> Status {
        auto cur = current_hash(fs_, path);
        CV_RETURN_IF_ERROR(cur);
        if (*cur != hash) return mismatch(path);
        return {};
    };
    const bool is_rename = op.kind == OperationKind::rename || op.kind == OperationKind::move;
    if (is_rename) {
        if (!op.new_path) return Status(ErrorCode::invalid_state, "rename operation without new_path");
        // after: content lives at new_path and path is free; before: the reverse.
        const std::string& occupied = after ? *op.new_path : op.path;
        const std::string& free_path = after ? op.path : *op.new_path;
        CV_RETURN_IF_ERROR(expect(occupied, after ? op.after_hash : op.before_hash));
        CV_RETURN_IF_ERROR(expect(free_path, std::nullopt));
        return {};
    }
    return expect(op.path, after ? op.after_hash : op.before_hash);
}

void OperationEngine::stamp(Operation& op) {
    op.id = new_id();
    op.workspace_id = workspace_id_;
    op.device_id = device_id_;
    if (hooks_.head_version) op.parent_version_id = hooks_.head_version();
    op.version_id = new_id();
    op.lamport = hooks_.next_lamport ? hooks_.next_lamport() : ++local_lamport_;
    op.created_at = now_rfc3339();
    op.idempotency_key = device_id_ + ":" + std::to_string(op.lamport);
}

Status OperationEngine::record_external(const std::string& path, std::optional<std::string> before,
                                         std::optional<std::string> after) {
    std::lock_guard lock(mu_);
    Operation op;
    op.kind = !before ? OperationKind::create : after ? OperationKind::edit : OperationKind::del;
    op.path = path;
    op.before_hash = std::move(before);
    op.after_hash = std::move(after);
    stamp(op);
    CV_RETURN_IF_ERROR(hooks_.on_applied(op));
    undo_.push(StackEntry{std::move(op), std::nullopt});
    redo_.clear();
    return {};
}

Result<Operation> OperationEngine::finish(Command& cmd, std::optional<std::string> restore_from,
                                          std::optional<std::string> reverts_id) {
    CV_RETURN_IF_ERROR(cmd.apply());

    Operation op;
    op.kind = cmd.kind();
    op.path = cmd.path();
    op.new_path = cmd.new_path();
    op.before_hash = cmd.before_hash();
    op.after_hash = cmd.after_hash();
    op.restore_from_version_id = std::move(restore_from);
    op.reverts_operation_id = std::move(reverts_id);
    stamp(op);

    if (hooks_.on_applied) {
        Status st = hooks_.on_applied(op);
        if (!st.ok()) {
            Status rb = cmd.revert();
            if (!rb.ok()) {
                return Result<Operation>(ErrorCode::integrity_failure,
                                         "on_applied failed (" + st.message() + ") and rollback failed (" +
                                             rb.message() + ")");
            }
            return st.error();
        }
    }
    return op;
}

Result<std::unique_ptr<Command>> OperationEngine::build_inverse(const Operation& op) const {
    using R = Result<std::unique_ptr<Command>>;
    switch (op.kind) {
        case OperationKind::create:
            return R(make_delete_command(fs_, store_, op.path));
        case OperationKind::edit: {
            auto b = blob(op.before_hash);
            CV_RETURN_IF_ERROR(b);
            return R(make_edit_command(fs_, store_, op.path, std::move(*b)));
        }
        case OperationKind::rename:
        case OperationKind::move:
            if (!op.new_path) return R(ErrorCode::invalid_state, "rename operation without new_path");
            return R(make_rename_command(fs_, store_, op.kind, *op.new_path, op.path));
        case OperationKind::del: {
            auto b = blob(op.before_hash);
            CV_RETURN_IF_ERROR(b);
            return R(make_create_command(fs_, store_, op.path, std::move(*b)));
        }
        case OperationKind::restore: {
            if (!op.before_hash) return R(make_delete_command(fs_, store_, op.path));
            auto b = blob(op.before_hash);
            CV_RETURN_IF_ERROR(b);
            return R(make_edit_command(fs_, store_, op.path, std::move(*b)));
        }
    }
    return R(ErrorCode::internal, "unknown operation kind");
}

Result<std::unique_ptr<Command>> OperationEngine::build_reapply(const Operation& op) const {
    using R = Result<std::unique_ptr<Command>>;
    switch (op.kind) {
        case OperationKind::create: {
            auto b = blob(op.after_hash);
            CV_RETURN_IF_ERROR(b);
            return R(make_create_command(fs_, store_, op.path, std::move(*b)));
        }
        case OperationKind::edit: {
            auto b = blob(op.after_hash);
            CV_RETURN_IF_ERROR(b);
            return R(make_edit_command(fs_, store_, op.path, std::move(*b)));
        }
        case OperationKind::rename:
        case OperationKind::move:
            if (!op.new_path) return R(ErrorCode::invalid_state, "rename operation without new_path");
            return R(make_rename_command(fs_, store_, op.kind, op.path, *op.new_path));
        case OperationKind::del:
            return R(make_delete_command(fs_, store_, op.path));
        case OperationKind::restore:
            if (!op.after_hash) return R(ErrorCode::invalid_state, "restore operation without after_hash");
            return R(make_restore_command(fs_, store_, op.path, *op.after_hash));
    }
    return R(ErrorCode::internal, "unknown operation kind");
}

Result<Operation> OperationEngine::execute(const OperationRequest& req) {
    std::lock_guard lock(mu_);

    auto path = normalize_relative_path(req.path);
    CV_RETURN_IF_ERROR(path);

    std::unique_ptr<Command> cmd;
    std::optional<std::string> restore_from;
    switch (req.kind) {
        case OperationKind::create:
        case OperationKind::edit: {
            if (!req.content_base64) {
                return Result<Operation>(ErrorCode::invalid_argument, "content_base64 is required for create/edit");
            }
            auto bytes = base64_decode(*req.content_base64);
            CV_RETURN_IF_ERROR(bytes);
            Bytes content = to_bytes(*bytes);
            cmd = req.kind == OperationKind::create ? make_create_command(fs_, store_, *path, std::move(content))
                                                    : make_edit_command(fs_, store_, *path, std::move(content));
            break;
        }
        case OperationKind::rename:
        case OperationKind::move: {
            if (!req.new_path) return Result<Operation>(ErrorCode::invalid_argument, "new_path is required");
            auto np = normalize_relative_path(*req.new_path);
            CV_RETURN_IF_ERROR(np);
            cmd = make_rename_command(fs_, store_, req.kind, *path, *np);
            break;
        }
        case OperationKind::del:
            cmd = make_delete_command(fs_, store_, *path);
            break;
        case OperationKind::restore: {
            if (!req.restore_from_version_id || !Uuid::is_valid(*req.restore_from_version_id)) {
                return Result<Operation>(ErrorCode::invalid_argument,
                                         "restore_from_version_id (uuid) is required for restore");
            }
            if (!hooks_.content_hash_at) {
                return Result<Operation>(ErrorCode::unsupported, "restore needs a content_hash_at hook");
            }
            auto h = hooks_.content_hash_at(*req.restore_from_version_id, *path);
            CV_RETURN_IF_ERROR(h);
            if (!h->has_value()) {
                return Result<Operation>(ErrorCode::not_found, "path does not exist in version: " + *path);
            }
            restore_from = *req.restore_from_version_id;
            cmd = make_restore_command(fs_, store_, *path, **h);
            break;
        }
    }

    auto op = finish(*cmd, std::move(restore_from), std::nullopt);
    CV_RETURN_IF_ERROR(op);
    undo_.push(StackEntry{*op, std::nullopt});
    redo_.clear();
    return op;
}

Result<Operation> OperationEngine::undo() {
    std::lock_guard lock(mu_);
    auto top = undo_.peek();
    CV_RETURN_IF_ERROR(top);
    StackEntry entry = **top;
    CV_RETURN_IF_ERROR(require_state(entry.op, /*after=*/true));
    auto cmd = build_inverse(entry.op);
    CV_RETURN_IF_ERROR(cmd);
    auto op = finish(**cmd, std::nullopt, entry.op.id);
    CV_RETURN_IF_ERROR(op);
    (void)undo_.pop();
    redo_.push(StackEntry{std::move(entry.op), op->id});
    return op;
}

Result<Operation> OperationEngine::redo() {
    std::lock_guard lock(mu_);
    auto top = redo_.peek();
    CV_RETURN_IF_ERROR(top);
    StackEntry entry = **top;
    CV_RETURN_IF_ERROR(require_state(entry.op, /*after=*/false));
    auto cmd = build_reapply(entry.op);
    CV_RETURN_IF_ERROR(cmd);
    auto op = finish(**cmd, entry.op.restore_from_version_id, entry.inverse_operation_id);
    CV_RETURN_IF_ERROR(op);
    (void)redo_.pop();
    undo_.push(StackEntry{std::move(entry.op), std::nullopt});
    return op;
}

void OperationEngine::clear_stacks() {
    std::lock_guard lock(mu_);
    undo_.clear();
    redo_.clear();
}

bool OperationEngine::can_undo() const {
    std::lock_guard lock(mu_);
    return !undo_.empty();
}
bool OperationEngine::can_redo() const {
    std::lock_guard lock(mu_);
    return !redo_.empty();
}
std::size_t OperationEngine::undo_size() const {
    std::lock_guard lock(mu_);
    return undo_.size();
}
std::size_t OperationEngine::redo_size() const {
    std::lock_guard lock(mu_);
    return redo_.size();
}

StackState OperationEngine::stack_state() const {
    std::lock_guard lock(mu_);
    StackState s;
    for (const auto& e : undo_) s.undo.push_back(summarize(e.op));
    for (const auto& e : redo_) s.redo.push_back(summarize(e.op));
    s.can_undo = !undo_.empty();
    s.can_redo = !redo_.empty();
    return s;
}

namespace {

Json entries_to_json(const LinkedStack<StackEntry>& stack) {
    Json arr = Json::array();
    for (const auto& e : stack) {
        Json j = {{"operation", to_json(e.op)}};
        if (e.inverse_operation_id) j["inverse_operation_id"] = *e.inverse_operation_id;
        arr.push_back(std::move(j));
    }
    return arr;
}

Status bad(const std::string& why) { return Status(ErrorCode::serialization_error, "stack state: " + why); }

bool hash_ok(const std::optional<std::string>& h) { return h && is_valid_content_hash(*h); }

Result<std::vector<StackEntry>> parse_entries(const Json& arr) {
    using R = Result<std::vector<StackEntry>>;
    if (!arr.is_array()) return R(bad("stack must be an array"));
    std::vector<StackEntry> out;
    for (const auto& item : arr) {
        if (!item.is_object() || !item.contains("operation")) return R(bad("entry needs an operation"));
        auto op = operation_from_json(item["operation"]);
        if (!op.ok()) return R(ErrorCode::serialization_error, "stack state: " + op.error().message);
        StackEntry e;
        e.op = std::move(*op);
        const Operation& o = e.op;
        auto canon = normalize_relative_path(o.path);
        if (!canon.ok() || *canon != o.path) return R(bad("non-canonical path: " + o.path));
        if (o.new_path) {
            auto cn = normalize_relative_path(*o.new_path);
            if (!cn.ok() || *cn != *o.new_path) return R(bad("non-canonical new_path"));
        }
        bool shape_ok = false;
        switch (o.kind) {
            case OperationKind::create: shape_ok = hash_ok(o.after_hash); break;
            case OperationKind::edit: shape_ok = hash_ok(o.before_hash) && hash_ok(o.after_hash); break;
            case OperationKind::rename:
            case OperationKind::move: shape_ok = o.new_path && hash_ok(o.before_hash); break;
            case OperationKind::del: shape_ok = hash_ok(o.before_hash); break;
            case OperationKind::restore: shape_ok = hash_ok(o.after_hash); break;
        }
        if (!shape_ok) return R(bad("operation " + o.id + " lacks required fields for its kind"));
        if (item.contains("inverse_operation_id")) {
            const auto& inv = item["inverse_operation_id"];
            if (!inv.is_string() || !Uuid::is_valid(inv.get<std::string>())) {
                return R(bad("invalid inverse_operation_id"));
            }
            e.inverse_operation_id = inv.get<std::string>();
        }
        out.push_back(std::move(e));
    }
    return out;
}

} // namespace

Json OperationEngine::serialize_stacks() const {
    std::lock_guard lock(mu_);
    return Json{{"version", 1},
                {"lamport", local_lamport_},
                {"undo", entries_to_json(undo_)},
                {"redo", entries_to_json(redo_)}};
}

Status OperationEngine::load_stacks(const Json& json) {
    if (!json.is_object()) return bad("expected an object");
    if (!json.contains("version") || !json["version"].is_number_integer() || json["version"].get<int>() != 1) {
        return bad("unsupported or missing version");
    }
    if (!json.contains("undo") || !json.contains("redo")) return bad("missing undo/redo");
    std::uint64_t lamport = 0;
    if (json.contains("lamport")) {
        if (!json["lamport"].is_number_unsigned()) return bad("invalid lamport");
        lamport = json["lamport"].get<std::uint64_t>();
    }
    auto undo = parse_entries(json["undo"]);
    CV_RETURN_IF_ERROR(undo);
    auto redo = parse_entries(json["redo"]);
    CV_RETURN_IF_ERROR(redo);

    for (const auto* v : {&*undo, &*redo}) {
        for (const auto& e : *v) lamport = std::max(lamport, e.op.lamport);
    }

    std::lock_guard lock(mu_);
    undo_.clear();
    redo_.clear();
    // Serialized top-first; push bottom-first to rebuild the same order.
    for (auto it = undo->rbegin(); it != undo->rend(); ++it) undo_.push(std::move(*it));
    for (auto it = redo->rbegin(); it != redo->rend(); ++it) redo_.push(std::move(*it));
    local_lamport_ = std::max(local_lamport_, lamport);
    return {};
}

} // namespace chronovault
