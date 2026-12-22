#include "chronovault/workspace/workspace.h"
#include "chronovault/workspace/watcher.h"

#include "chronovault/integrity.h"
#include "chronovault/log.h"
#include "chronovault/path_guard.h"
#include "chronovault/sha256.h"
#include "chronovault/snapshot/file_content_store.h"
#include "chronovault/snapshot/local_fs.h"
#include "chronovault/sync/queue_json.h"
#include "chronovault/uuid.h"

#include "../sync/file_io.h"

#include <algorithm>
#include <fstream>
#include <mutex>
#include <set>
#include <sstream>
#include <unordered_map>
#include <unordered_set>

namespace chronovault {

namespace fs = std::filesystem;
using sync::detail::AppendFile;
using sync::detail::write_file_atomic;

namespace {

constexpr std::string_view kComponent = "workspace";
constexpr int kConfigFormat = 1;
constexpr int kEncryptedConfigFormat = 2;
constexpr int kCheckpointFormat = 1;
constexpr std::size_t kFileMapCacheLimit = 64;
constexpr std::size_t kMaxDiffBytes = 2 * 1024 * 1024;  // larger files get no line diff

Error err(ErrorCode c, std::string m) { return Error{c, std::move(m)}; }

Result<std::string> read_text(const fs::path& p) {
    std::ifstream in(p, std::ios::binary);
    if (!in) return err(ErrorCode::io_error, "cannot read " + p.string());
    std::ostringstream ss;
    ss << in.rdbuf();
    if (in.bad()) return err(ErrorCode::io_error, "cannot read " + p.string());
    return ss.str();
}

std::string hash_of(const Bytes& b) { return content_hash(std::span<const std::uint8_t>(b.data(), b.size())); }

/// Display label of the version an operation creates. Not part of any hash.
/// An undo reverts an ordinary operation; a redo reverts the undo's inverse.
std::string label_for(const Operation& op, const std::unordered_map<std::string, Operation>& known) {
    std::string base = std::string(to_string(op.kind)) + " " + op.path;
    if (op.new_path) base += " -> " + *op.new_path;
    if (!op.reverts_operation_id) return base;
    auto it = known.find(*op.reverts_operation_id);
    bool redo = it != known.end() && it->second.reverts_operation_id.has_value();
    return (redo ? "redo: " : "undo: ") + base;
}

/// Applies the file-tree effect of `op` to `m`.
void apply_delta(FileMap& m, const Operation& op) {
    switch (op.kind) {
        case OperationKind::create:
        case OperationKind::edit:
        case OperationKind::restore:
            if (op.after_hash) m[op.path] = *op.after_hash;
            else m.erase(op.path);
            break;
        case OperationKind::del:
            m.erase(op.path);
            break;
        case OperationKind::rename:
        case OperationKind::move:
            m.erase(op.path);
            if (op.new_path && op.after_hash) m[*op.new_path] = *op.after_hash;
            break;
    }
}

/// Transport placeholder: the host (Flutter/Supabase, the CLI) drives network
/// I/O itself through cv_sync_pending / cv_sync_ack / cv_sync_import.
class HostDrivenTransport final : public sync::ISyncTransport {
public:
    Result<std::vector<sync::PushResult>> push(const std::vector<Operation>&) override {
        return err(ErrorCode::unsupported, "sync transport is driven by the host");
    }
    Result<sync::PullResult> pull(const std::string&) override {
        return err(ErrorCode::unsupported, "sync transport is driven by the host");
    }
};

}  // namespace

std::string root_version_id_for(const std::string& workspace_id) {
    // Name-based UUID (RFC 9562 version 8 layout) from SHA-256, so every device
    // that knows the workspace id derives the same root and histories link up.
    Sha256 h;
    h.update(std::string_view("chronovault-root-v1:"));
    h.update(std::string_view(workspace_id));
    auto d = h.finish();
    std::array<std::uint8_t, 16> b{};
    std::copy_n(d.begin(), 16, b.begin());
    b[6] = static_cast<std::uint8_t>((b[6] & 0x0F) | 0x80);
    b[8] = static_cast<std::uint8_t>((b[8] & 0x3F) | 0x80);
    return Uuid(b).to_string();
}

namespace {
std::string main_branch_id_for(const std::string& workspace_id) {
    Sha256 h;
    h.update(std::string_view("chronovault-main-branch-v1:"));
    h.update(std::string_view(workspace_id));
    auto d = h.finish();
    std::array<std::uint8_t, 16> b{};
    std::copy_n(d.begin(), 16, b.begin());
    b[6] = static_cast<std::uint8_t>((b[6] & 0x0F) | 0x80);
    b[8] = static_cast<std::uint8_t>((b[8] & 0x3F) | 0x80);
    return Uuid(b).to_string();
}
}  // namespace

// ---------------------------------------------------------------------------

struct Workspace::Impl {
    WorkspaceOptions opt;
    std::string workspace_id;
    std::string root_id;
    std::string state_component;  // first path component of state_dir inside root ("" if outside)

    std::unique_ptr<FileContentStore> store;
    std::unique_ptr<LocalWorkspaceFs> fs;
    std::shared_ptr<sync::LamportClock> lamport;
    std::optional<graph::VersionTree> tree;
    std::unordered_map<std::string, Operation> ops;  // id -> operation (local and imported)
    std::unique_ptr<OperationEngine> engine;
    std::shared_ptr<sync::DurableOperationQueue> queue;
    std::unique_ptr<sync::SyncEngine> sync;

    AppendFile journal;
    std::size_t journal_records = 0;
    std::uint64_t queue_watermark = 0;  // own ops with lamport <= this are known to be queued
    bool enqueue_failed = false;

    mutable std::unordered_map<std::string, std::shared_ptr<const FileMap>> file_maps;
    mutable std::mutex mu;

    fs::path config_path() const { return opt.state_dir / "config.json"; }
    fs::path checkpoint_path() const { return opt.state_dir / "history.json"; }
    fs::path journal_path() const { return opt.state_dir / "history.journal"; }
    fs::path stacks_path() const { return opt.state_dir / "stacks.json"; }
    fs::path manifests_dir() const { return opt.state_dir / "manifests"; }

    /// Parent to record for an operation applied at the current head. The root
    /// version exists only on clients, so per the contract the first operation
    /// on it has parent_version_id = null (the server has no root row).
    std::optional<std::string> parent_for_head() const {
        const std::string& h = tree->head_version_id();
        if (h == root_id) return std::nullopt;
        return h;
    }

    /// Re-checks operation <-> version links and both hashes (CV-14).
    Status verify_links(std::size_t* versions_out = nullptr, std::size_t* ops_out = nullptr) const {
        const Json tree_json = tree->to_json();  // keep alive for the loop below
        std::unordered_set<std::string> linked;
        std::size_t versions = 0;
        for (const auto& vj : tree_json["versions"]) {
            auto ver = version_from_json(vj);
            CV_RETURN_IF_ERROR(ver);
            ++versions;
            if (ver->parent_ids.empty()) continue;
            if (!ver->operation_id) return err(ErrorCode::integrity_failure, "version " + ver->id + " has no operation");
            auto it = ops.find(*ver->operation_id);
            if (it == ops.end()) return err(ErrorCode::integrity_failure, "operation missing for version " + ver->id);
            const Operation& op = it->second;
            if (op.version_id != ver->id || op.lamport != ver->lamport ||
                op.parent_version_id.value_or(root_id) != ver->parent_ids.front())
                return err(ErrorCode::integrity_failure, "operation " + op.id + " does not match version " + ver->id);
            if (!ver->operation_hash || operation_hash(op) != *ver->operation_hash)
                return err(ErrorCode::integrity_failure, "operation " + op.id + " was modified after it was recorded");
            if (op.version_hash && op.version_hash != ver->version_hash)
                return err(ErrorCode::integrity_failure, "operation " + op.id + " carries a wrong version_hash");
            linked.insert(op.id);
        }
        for (const auto& [id, op] : ops)
            if (!linked.count(id)) return err(ErrorCode::integrity_failure, "operation " + id + " has no version");
        if (versions_out) *versions_out = versions;
        if (ops_out) *ops_out = ops.size();
        return {};
    }

    // ---- paths --------------------------------------------------------------
    Status guard_path(const std::string& canonical) const {
        if (state_component.empty()) return {};
        auto slash = canonical.find('/');
        std::string first = canonical.substr(0, slash);
        if (first == state_component)
            return err(ErrorCode::path_outside_workspace, "path is inside ChronoVault's state directory: " + canonical);
        return {};
    }

    Result<std::optional<std::string>> current_hash(const std::string& path) const {
        if (!fs->exists(path)) return std::optional<std::string>{};
        auto bytes = fs->read(path);
        CV_RETURN_IF_ERROR(bytes);
        return std::optional<std::string>(hash_of(*bytes));
    }

    // ---- persistence -------------------------------------------------------
    Json checkpoint_json() const {
        Json opsj = Json::array();
        std::vector<const Operation*> sorted;
        sorted.reserve(ops.size());
        for (const auto& [id, op] : ops) sorted.push_back(&op);
        std::sort(sorted.begin(), sorted.end(), [](const Operation* a, const Operation* b) {
            return a->lamport != b->lamport ? a->lamport < b->lamport : a->id < b->id;
        });
        for (const auto* op : sorted) opsj.push_back(to_json(*op));
        return Json{{"format", kCheckpointFormat},
                    {"tree", tree->to_json()},
                    {"operations", std::move(opsj)},
                    {"queue_watermark", queue_watermark}};
    }

    Status write_checkpoint() {
        std::uint64_t mark = queue_watermark;
        if (!enqueue_failed) {
            for (const auto& [id, op] : ops)
                if (op.device_id == opt.device_id) mark = std::max(mark, op.lamport);
        }
        std::uint64_t saved = queue_watermark;
        queue_watermark = mark;
        Status st = write_file_atomic(checkpoint_path(), checkpoint_json().dump(), opt.fsync);
        if (!st.ok()) {
            queue_watermark = saved;
            return st;
        }
        // The checkpoint now covers every journal record: start a new journal.
        journal.close();
        CV_RETURN_IF_ERROR(write_file_atomic(journal_path(), "", opt.fsync));
        CV_RETURN_IF_ERROR(journal.open(journal_path()));
        journal_records = 0;
        enqueue_failed = false;
        return {};
    }

    /// One atomic journal line: new operations + versions and the full branch state.
    Status append_state(const std::vector<Operation>& new_ops, const std::vector<Version>& new_versions) {
        Json opsj = Json::array();
        for (const auto& op : new_ops) opsj.push_back(to_json(op));
        Json vj = Json::array();
        for (const auto& v : new_versions) vj.push_back(to_json(v));
        Json bj = tree->branches_json();
        Json rec{{"t", "state"},
                 {"operations", std::move(opsj)},
                 {"versions", std::move(vj)},
                 {"branches", std::move(bj["branches"])},
                 {"archived_branch_ids", std::move(bj["archived_branch_ids"])},
                 {"head_version_id", tree->head_version_id()},
                 {"current_branch_id", tree->current_branch_id()}};
        CV_RETURN_IF_ERROR(journal.append(rec.dump() + "\n", opt.fsync));
        if (++journal_records >= std::max<std::size_t>(1, opt.checkpoint_every)) {
            Status st = write_checkpoint();
            if (!st.ok()) log::warn(kComponent, "checkpoint failed (journal kept): " + st.message());
        }
        return {};
    }

    /// Loads checkpoint + journal into tree/ops. Truncates a torn journal tail.
    Status load_history() {
        auto cp_text = read_text(checkpoint_path());
        CV_RETURN_IF_ERROR(cp_text);
        auto cp = parse_json(*cp_text);
        if (!cp.ok() || !cp->is_object() || !cp->contains("tree") || !cp->contains("operations"))
            return err(ErrorCode::integrity_failure, "history checkpoint is corrupt");
        if (!(*cp)["format"].is_number_integer() || (*cp)["format"].get<int>() != kCheckpointFormat)
            return err(ErrorCode::unsupported, "unsupported history checkpoint format");

        Json doc = std::move((*cp)["tree"]);
        if (!doc.is_object() || !doc.contains("versions") || !doc["versions"].is_array())
            return err(ErrorCode::integrity_failure, "history checkpoint tree is corrupt");
        std::unordered_set<std::string> version_ids;
        for (const auto& v : doc["versions"])
            if (v.is_object() && v.contains("id") && v["id"].is_string()) version_ids.insert(v["id"].get<std::string>());

        std::unordered_map<std::string, Operation> loaded;
        auto add_ops = [&](const Json& arr) -> Status {
            if (!arr.is_array()) return err(ErrorCode::integrity_failure, "history operations must be an array");
            for (const auto& oj : arr) {
                auto op = operation_from_json(oj);
                if (!op.ok()) return err(ErrorCode::integrity_failure, "corrupt operation in history: " + op.error().message);
                loaded[op->id] = std::move(*op);
            }
            return {};
        };
        CV_RETURN_IF_ERROR(add_ops((*cp)["operations"]));
        if (cp->contains("queue_watermark") && (*cp)["queue_watermark"].is_number_unsigned())
            queue_watermark = (*cp)["queue_watermark"].get<std::uint64_t>();

        std::size_t records = 0;
        if (fs::exists(journal_path())) {
            auto text = read_text(journal_path());
            CV_RETURN_IF_ERROR(text);
            std::size_t complete = text->rfind('\n');
            complete = complete == std::string::npos ? 0 : complete + 1;
            if (complete != text->size()) {
                log::warn(kComponent, "dropping torn history journal tail");
                CV_RETURN_IF_ERROR(write_file_atomic(journal_path(), std::string_view(*text).substr(0, complete), opt.fsync));
            }
            std::istringstream lines(text->substr(0, complete));
            std::string line;
            std::size_t lineno = 0;
            while (std::getline(lines, line)) {
                ++lineno;
                if (line.empty()) continue;
                auto rec = parse_json(line);
                if (!rec.ok() || !rec->is_object() || !(*rec).contains("t"))
                    return err(ErrorCode::integrity_failure, "history journal line " + std::to_string(lineno) + " is corrupt");
                const Json& r = *rec;
                if (r["t"] != "state") continue;  // forward compatible: ignore unknown records
                CV_RETURN_IF_ERROR(add_ops(r.value("operations", Json::array())));
                for (const auto& v : r.value("versions", Json::array())) {
                    if (!v.is_object() || !v.contains("id") || !v["id"].is_string())
                        return err(ErrorCode::integrity_failure, "corrupt version in history journal");
                    if (version_ids.insert(v["id"].get<std::string>()).second) doc["versions"].push_back(v);
                }
                for (const char* k : {"branches", "archived_branch_ids", "head_version_id", "current_branch_id"})
                    if (r.contains(k)) doc[k] = r[k];
                ++records;
            }
        }
        auto t = graph::VersionTree::from_json(doc);
        if (!t.ok()) return err(t.code() == ErrorCode::serialization_error ? ErrorCode::integrity_failure : t.code(),
                                "history is corrupt: " + t.error().message);
        tree = std::move(*t);
        ops = std::move(loaded);
        file_maps.clear();
        journal_records = records;
        return {};
    }

    /// Recovers in-memory state after a failed journal write.
    void reload_after_failure() {
        journal.close();
        Status st = load_history();
        if (st.ok()) st = journal.open(journal_path());
        if (!st.ok()) log::error(kComponent, "could not reload history after a failed write: " + st.message());
    }

    void persist_stacks() {
        Status st = write_file_atomic(stacks_path(), engine->serialize_stacks().dump(), opt.fsync);
        if (!st.ok()) log::warn(kComponent, "could not persist undo/redo stacks: " + st.message());
    }

    // ---- file maps -----------------------------------------------------------
    Result<std::shared_ptr<const FileMap>> files_at(const std::string& version_id, const LongOpContext& ctx = {}) const {
        CV_RETURN_IF_ERROR(ctx.check_cancel());
        if (auto it = file_maps.find(version_id); it != file_maps.end()) return it->second;
        if (!tree->has_version(version_id)) return err(ErrorCode::not_found, "unknown version: " + version_id);
        std::vector<const Version*> chain;
        std::string cur = version_id;
        std::shared_ptr<const FileMap> base;
        while (true) {
            CV_RETURN_IF_ERROR(ctx.check_cancel());
            if (auto it = file_maps.find(cur); it != file_maps.end()) { base = it->second; break; }
            const Version* v = tree->find_version(cur);
            if (!v) return err(ErrorCode::integrity_failure, "version chain broken at " + cur);
            if (v->parent_ids.empty()) { base = std::make_shared<const FileMap>(); break; }  // root: empty tree
            chain.push_back(v);
            cur = v->parent_ids.front();
        }
        FileMap m = *base;
        for (auto it = chain.rbegin(); it != chain.rend(); ++it) {
            CV_RETURN_IF_ERROR(ctx.check_cancel());
            const Version* v = *it;
            if (!v->operation_id) return err(ErrorCode::integrity_failure, "version " + v->id + " has no operation");
            auto op = ops.find(*v->operation_id);
            if (op == ops.end()) return err(ErrorCode::integrity_failure, "operation missing for version " + v->id);
            apply_delta(m, op->second);
        }
        if (file_maps.size() >= kFileMapCacheLimit) {
            auto head = file_maps.find(tree->head_version_id());
            std::shared_ptr<const FileMap> keep = head == file_maps.end() ? nullptr : head->second;
            file_maps.clear();
            if (keep) file_maps.emplace(tree->head_version_id(), keep);
        }
        auto out = std::make_shared<const FileMap>(std::move(m));
        file_maps.emplace(version_id, out);
        return out;
    }

    // ---- commits -------------------------------------------------------------
    /// Records an operation that is already applied to the workspace (or, for
    /// remote ops, is being imported): new version on the graph, journal, queue.
    Status commit(const Operation& in, bool local) {
        graph::NewVersion nv;
        nv.parent_ids = {in.parent_version_id.value_or(root_id)};
        nv.operation_id = in.id;
        nv.version_id = in.version_id;
        nv.lamport = in.lamport;
        nv.created_at = in.created_at;
        nv.label = label_for(in, ops);
        nv.operation_hash = operation_hash(in);
        nv.expected_version_hash = in.version_hash;  // a remote claim must recompute exactly
        auto added = tree->add_version(nv);
        CV_RETURN_IF_ERROR(added);

        Operation op = in;
        op.version_hash = added->version.version_hash;
        ops[op.id] = op;
        Status st = append_state({op}, {added->version});
        if (!st.ok()) {
            reload_after_failure();  // drops the in-memory version again
            return st;
        }
        // Derive the new head tree from the parent's, if it is cached.
        if (auto p = file_maps.find(nv.parent_ids.front()); p != file_maps.end()) {
            FileMap m = *p->second;
            apply_delta(m, op);
            if (file_maps.size() >= kFileMapCacheLimit) file_maps.clear();
            file_maps[op.version_id] = std::make_shared<const FileMap>(std::move(m));
        }
        if (local) {
            auto q = sync->enqueue(op);
            if (!q.ok()) {
                enqueue_failed = true;
                log::warn(kComponent, "operation recorded but not queued for sync: " + q.error().message);
            }
        }
        return {};
    }
};

// ---------------------------------------------------------------------------

Workspace::Workspace(std::unique_ptr<Impl> impl) : impl_(std::move(impl)) {
    workspace_id_ = impl_->workspace_id;
    device_id_ = impl_->opt.device_id;
    root_ = impl_->opt.root;
    state_dir_ = impl_->opt.state_dir;
}

Workspace::~Workspace() {
    if (!impl_) return;
    Status st = flush();
    if (!st.ok()) log::warn(kComponent, "flush on close failed: " + st.message());
}

Result<std::unique_ptr<Workspace>> Workspace::open(
    const WorkspaceOptions& in, std::optional<std::span<const std::uint8_t>> key) {
    auto impl = std::make_unique<Impl>();
    WorkspaceOptions& o = impl->opt;
    o = in;

    auto dev = Uuid::parse(o.device_id);
    if (!dev || dev->is_nil()) return err(ErrorCode::invalid_argument, "device_id must be a UUID");
    o.device_id = dev->to_string();
    if (!o.workspace_id.empty()) {
        auto ws = Uuid::parse(o.workspace_id);
        if (!ws || ws->is_nil()) return err(ErrorCode::invalid_argument, "workspace_id must be a UUID");
        o.workspace_id = ws->to_string();
    }
    std::error_code ec;
    if (o.root.empty() || !fs::is_directory(o.root, ec)) return err(ErrorCode::not_found, "workspace root is not a directory");
    if (o.state_dir.empty()) return err(ErrorCode::invalid_argument, "state_dir is required");
    o.root = fs::weakly_canonical(o.root, ec);
    if (ec) return err(ErrorCode::io_error, "cannot resolve workspace root: " + ec.message());
    fs::create_directories(o.state_dir, ec);
    if (ec) return err(ErrorCode::io_error, "cannot create state dir: " + ec.message());
    o.state_dir = fs::weakly_canonical(o.state_dir, ec);
    if (ec) return err(ErrorCode::io_error, "cannot resolve state dir: " + ec.message());
    if (o.state_dir == o.root) return err(ErrorCode::invalid_argument, "state_dir must not be the workspace root");

    // A state dir inside the workspace is hidden from scans and from operations.
    auto rel = o.state_dir.lexically_relative(o.root);
    if (!rel.empty() && *rel.begin() != ".." && rel.is_relative()) impl->state_component = rel.begin()->string();
    auto ignored = LocalWorkspaceFs::default_ignored_names();
    if (!impl->state_component.empty()) ignored.insert(impl->state_component);

    // Workspace identity.
    bool fresh = !fs::exists(impl->config_path());
    std::string stored_key_id = "none";
    if (fresh) {
        impl->workspace_id = o.workspace_id.empty() ? new_id() : o.workspace_id;
    } else {
        auto text = read_text(impl->config_path());
        CV_RETURN_IF_ERROR(text);
        auto cfg = parse_json(*text);
        if (!cfg.ok() || !cfg->is_object() || !(*cfg).contains("workspace_id") || !(*cfg)["workspace_id"].is_string() ||
            !Uuid::is_valid((*cfg)["workspace_id"].get<std::string>()))
            return err(ErrorCode::integrity_failure, "state dir config.json is corrupt");
        if ((*cfg)["format"] == kEncryptedConfigFormat && (*cfg)["blob_key_id"].is_string() &&
            (*cfg)["blob_key_id"] != "none") {
            stored_key_id = (*cfg)["blob_key_id"].get<std::string>();
        } else if ((*cfg)["format"] != kConfigFormat || cfg->contains("blob_key_id")) {
            return err(ErrorCode::integrity_failure, "invalid workspace blob configuration");
        }
        impl->workspace_id = Uuid::parse((*cfg)["workspace_id"].get<std::string>())->to_string();
        if (!o.workspace_id.empty() && o.workspace_id != impl->workspace_id)
            return err(ErrorCode::invalid_argument, "state dir belongs to workspace " + impl->workspace_id);
    }
    impl->root_id = root_version_id_for(impl->workspace_id);

    std::shared_ptr<const IBlobCipher> cipher = std::make_shared<NullCipher>();
    if (key) {
        auto encrypted = make_xchacha20_cipher(*key, impl->workspace_id);
        CV_RETURN_IF_ERROR(encrypted);
        cipher = std::move(*encrypted);
    }
    if (fresh) {
        Json cfg{{"format", key ? kEncryptedConfigFormat : kConfigFormat}, {"workspace_id", impl->workspace_id}};
        if (key) cfg["blob_key_id"] = cipher->key_id();
        CV_RETURN_IF_ERROR(write_file_atomic(impl->config_path(), cfg.dump(), o.fsync));
    } else if (stored_key_id != cipher->key_id()) {
        return err(ErrorCode::crypto_error, "workspace blob key or encryption mode mismatch");
    }

    auto store = FileContentStore::open(o.state_dir / "store", std::move(cipher));
    CV_RETURN_IF_ERROR(store);
    impl->store = std::move(*store);
    impl->fs = std::make_unique<LocalWorkspaceFs>(o.root, ignored, ignore_workspace_entry);
    auto lamport = sync::LamportClock::open(o.state_dir / "lamport");
    CV_RETURN_IF_ERROR(lamport);
    impl->lamport = std::move(*lamport);

    // History.
    if (fresh || !fs::exists(impl->checkpoint_path())) {
        graph::RootOptions ro;
        ro.version_id = impl->root_id;
        ro.branch_id = main_branch_id_for(impl->workspace_id);
        ro.label = "Workspace created";
        auto t = graph::VersionTree::create_root(ro);
        CV_RETURN_IF_ERROR(t);
        impl->tree = std::move(*t);
        CV_RETURN_IF_ERROR(write_file_atomic(impl->checkpoint_path(), impl->checkpoint_json().dump(), o.fsync));
        CV_RETURN_IF_ERROR(write_file_atomic(impl->journal_path(), "", o.fsync));
    } else {
        CV_RETURN_IF_ERROR(impl->load_history());  // includes VersionTree::verify_chain()
        CV_RETURN_IF_ERROR(impl->verify_links());
    }
    CV_RETURN_IF_ERROR(impl->journal.open(impl->journal_path()));
    if (impl->tree->root_id() != impl->root_id)
        return err(ErrorCode::integrity_failure, "history root does not belong to this workspace");

    // Lamport must stay ahead of everything already recorded.
    std::uint64_t max_l = 0;
    for (const auto& [id, op] : impl->ops) max_l = std::max(max_l, op.lamport);
    if (impl->lamport->value() < max_l) impl->lamport->observe(max_l);

    // Sync.
    auto queue = sync::DurableOperationQueue::open(o.state_dir / "sync", {.fsync = o.fsync});
    CV_RETURN_IF_ERROR(queue);
    impl->queue = std::shared_ptr<sync::DurableOperationQueue>(std::move(*queue));

    auto ws = std::unique_ptr<Workspace>(new Workspace(std::move(impl)));
    Impl& I = *ws->impl_;
    sync::SyncEngineConfig sc;
    sc.workspace_id = I.workspace_id;
    sc.device_id = o.device_id;
    sc.blob_sizes = [store = I.store.get()](std::string_view hash) { return store->blob_sizes(hash); };
    sync::SyncEngineDeps deps;
    deps.queue = I.queue;
    deps.transport = std::make_shared<HostDrivenTransport>();
    // The workspace outlives its sync engine: non-owning shared_ptr.
    deps.sink = std::shared_ptr<sync::IHistorySink>(std::shared_ptr<void>{}, static_cast<sync::IHistorySink*>(ws.get()));
    deps.lamport = I.lamport;
    I.sync = std::make_unique<sync::SyncEngine>(std::move(sc), std::move(deps));

    // Re-queue own operations a crash may have kept out of the queue (dedupe makes this a no-op otherwise).
    for (const auto& [id, op] : I.ops) {
        if (op.device_id == o.device_id && op.lamport > I.queue_watermark) {
            auto q = I.sync->enqueue(op);
            if (!q.ok()) log::warn(kComponent, "could not re-queue operation " + op.id + ": " + q.error().message);
        }
    }

    // Operation engine wired to the graph, the shared Lamport clock and the queue.
    HistoryHooks hooks;
    Impl* ip = &I;
    hooks.head_version = [ip]() -> std::optional<std::string> { return ip->parent_for_head(); };
    hooks.next_lamport = [ip]() { return ip->lamport->tick(); };
    hooks.on_applied = [ip](const Operation& op) { return ip->commit(op, /*local=*/true); };
    hooks.content_hash_at = [ip](const std::string& version_id,
                                 const std::string& path) -> Result<std::optional<std::string>> {
        auto m = ip->files_at(version_id);
        CV_RETURN_IF_ERROR(m);
        auto it = (*m)->find(path);
        if (it == (*m)->end()) return std::optional<std::string>{};
        return std::optional<std::string>(it->second);
    };
    I.engine = std::make_unique<OperationEngine>(*I.fs, *I.store, I.workspace_id, o.device_id, std::move(hooks),
                                                 EngineOptions{o.stack_capacity});
    if (fs::exists(I.stacks_path())) {
        auto text = read_text(I.stacks_path());
        auto j = text.ok() ? parse_json(*text) : Result<Json>(text.error());
        Status st = j.ok() ? I.engine->load_stacks(*j) : Status(j.error());
        if (!st.ok()) log::warn(kComponent, "ignoring unreadable undo/redo stacks: " + st.message());
    }

    // A brand-new workspace adopts the files already in the folder as history.
    if (fresh) {
        // Match the watcher's link policy. An in-tree alias can otherwise
        // import a file under an excluded directory (e.g. compile_commands.json).
        auto files = I.fs->scan_files({}, /*skip_links=*/true);
        CV_RETURN_IF_ERROR(files);
        for (const auto& f : *files) {
            auto bytes = I.fs->read(f.path);
            CV_RETURN_IF_ERROR(bytes);
            auto hash = I.store->put(*bytes);
            CV_RETURN_IF_ERROR(hash);
            Operation op;
            op.id = new_id();
            op.workspace_id = I.workspace_id;
            op.device_id = o.device_id;
            op.kind = OperationKind::create;
            op.path = f.path;
            op.parent_version_id = I.parent_for_head();
            op.version_id = new_id();
            op.after_hash = *hash;
            op.lamport = I.lamport->tick();
            op.created_at = now_rfc3339();
            op.idempotency_key = o.device_id + ":" + std::to_string(op.lamport);
            CV_RETURN_IF_ERROR(I.commit(op, /*local=*/true));
        }
        log::info(kComponent, "initialized workspace " + I.workspace_id + " (" + std::to_string(files->size()) +
                                  " existing files recorded)");
    }
    return ws;
}

Status Workspace::flush() {
    std::lock_guard lock(impl_->mu);
    impl_->persist_stacks();
    return impl_->write_checkpoint();
}

// ---- operations -------------------------------------------------------------

Result<Operation> Workspace::execute(const OperationRequest& request) {
    std::lock_guard lock(impl_->mu);
    auto p = normalize_relative_path(request.path);
    CV_RETURN_IF_ERROR(p);
    CV_RETURN_IF_ERROR(impl_->guard_path(*p));
    if (request.new_path) {
        auto np = normalize_relative_path(*request.new_path);
        CV_RETURN_IF_ERROR(np);
        CV_RETURN_IF_ERROR(impl_->guard_path(*np));
    }
    if (request.restore_from_version_id) {
        auto id = Uuid::parse(*request.restore_from_version_id);
        if (!id) return err(ErrorCode::invalid_argument, "restore_from_version_id must be a UUID");
        if (!impl_->tree->has_version(id->to_string()))
            return err(ErrorCode::not_found, "unknown version: " + *request.restore_from_version_id);
    }
    auto op = impl_->engine->execute(request);
    CV_RETURN_IF_ERROR(op);
    impl_->persist_stacks();
    return impl_->ops.at(op->id);
}

Result<Operation> Workspace::undo() {
    std::lock_guard lock(impl_->mu);
    auto op = impl_->engine->undo();
    CV_RETURN_IF_ERROR(op);
    impl_->persist_stacks();
    return impl_->ops.at(op->id);
}

Result<Operation> Workspace::redo() {
    std::lock_guard lock(impl_->mu);
    auto op = impl_->engine->redo();
    CV_RETURN_IF_ERROR(op);
    impl_->persist_stacks();
    return impl_->ops.at(op->id);
}

StackState Workspace::stack_state() const {
    std::lock_guard lock(impl_->mu);
    return impl_->engine->stack_state();
}

const LocalWorkspaceFs& Workspace::watch_fs() const { return *impl_->fs; }

Result<Workspace::CaptureResult> Workspace::capture_change(const WatchEvent& event, std::uint64_t max_file_bytes) {
    std::lock_guard lock(impl_->mu);
    Impl& I = *impl_;
    const auto& path = event.path;
    CV_RETURN_IF_ERROR(I.guard_path(path));
    auto resolved = resolve_in_workspace(root_, path);
    CV_RETURN_IF_ERROR(resolved);
    // Skip aliases, including links to the private state inside this root.
    if (*resolved != root_ / fs::path(path)) return CaptureResult::skipped;

    auto files = I.files_at(I.tree->head_version_id());
    CV_RETURN_IF_ERROR(files);
    std::optional<std::string> before, after;
    if (auto it = (*files)->find(path); it != (*files)->end()) before = it->second;
    std::error_code ec;
    auto type = fs::symlink_status(*resolved, ec);
    if (type.type() == fs::file_type::not_found) {
        // A missing remote blob, a failed scan or a transient read failure
        // must never synthesize a deletion.
        if (!event.removed || !before) return CaptureResult::unchanged;
    } else {
        if (ec) return err(ErrorCode::io_error, "cannot inspect changed file");
        if (!fs::is_regular_file(type)) return CaptureResult::skipped;
        auto size = fs::file_size(*resolved, ec);
        if (ec) return CaptureResult::retry;
        if (size > max_file_bytes) return CaptureResult::skipped;
        auto time = fs::last_write_time(*resolved, ec);
        if (ec) return CaptureResult::retry;
        auto bytes = I.fs->read_bounded(path, max_file_bytes);
        if (bytes.code() == ErrorCode::unsupported) return CaptureResult::skipped;
        if (bytes.code() == ErrorCode::not_found) return CaptureResult::retry;
        CV_RETURN_IF_ERROR(bytes);
        if (bytes->size() != size || fs::last_write_time(*resolved, ec) != time || ec)
            return CaptureResult::retry;
        auto hash = I.store->put(*bytes);
        CV_RETURN_IF_ERROR(hash);
        after = std::move(*hash);
        if (before == after) return CaptureResult::unchanged;
    }
    // An undo must be possible. Wait for remote content if necessary.
    if (before && !I.store->contains(*before)) return CaptureResult::skipped;
    CV_RETURN_IF_ERROR(I.engine->record_external(path, before, after));
    I.persist_stacks();
    return CaptureResult::recorded;
}

// ---- history ----------------------------------------------------------------

Json Workspace::history_json() const {
    std::lock_guard lock(impl_->mu);
    const auto& t = *impl_->tree;
    Json branches = Json::array();
    for (const auto& b : t.list_branches()) branches.push_back(to_json(b));
    Json full = t.to_json();
    return Json{{"head", t.head_version_id()},
                {"current_branch", t.current_branch_id()},
                {"branches", std::move(branches)},
                {"versions", std::move(full["versions"])},
                {"archived_branch_ids", std::move(full["archived_branch_ids"])}};
}

Result<Branch> Workspace::create_branch(const std::string& name, const std::string& from_version_id) {
    std::lock_guard lock(impl_->mu);
    std::string from;
    if (!from_version_id.empty()) {
        auto id = Uuid::parse(from_version_id);
        if (!id) return err(ErrorCode::invalid_argument, "from_version_id must be a UUID");
        from = id->to_string();
    }
    auto b = impl_->tree->create_branch(name, from, BranchOrigin::user);
    CV_RETURN_IF_ERROR(b);
    Status st = impl_->append_state({}, {});
    if (!st.ok()) {
        impl_->reload_after_failure();
        return st.error();
    }
    return *b;
}

Result<std::string> Workspace::checkout(const std::string& version_id_in, const LongOpContext& ctx) {
    std::lock_guard lock(impl_->mu);
    Impl& I = *impl_;
    auto vid = Uuid::parse(version_id_in);
    if (!vid) return err(ErrorCode::invalid_argument, "version id must be a UUID");
    const std::string version_id = vid->to_string();
    auto target = I.files_at(version_id, ctx);
    CV_RETURN_IF_ERROR(target);
    auto current = I.files_at(I.tree->head_version_id(), ctx);
    CV_RETURN_IF_ERROR(current);

    struct Change {
        std::string path;
        std::optional<std::string> want;  // nullopt => remove
        std::optional<std::string> had;   // workspace content before (for rollback)
    };
    std::set<std::string> paths;
    for (const auto& [p, h] : **target) paths.insert(p);
    for (const auto& [p, h] : **current) paths.insert(p);

    std::vector<Change> changes;
    std::vector<std::string> dirty;
    std::uint64_t done = 0;
    const std::uint64_t total = paths.size();
    ctx.report("scan", 0, total);
    for (const auto& p : paths) {
        CV_RETURN_IF_ERROR(ctx.check_cancel());
        auto actual = I.current_hash(p);
        CV_RETURN_IF_ERROR(actual);
        std::optional<std::string> want, recorded;
        if (auto it = (*target)->find(p); it != (*target)->end()) want = it->second;
        if (auto it = (*current)->find(p); it != (*current)->end()) recorded = it->second;
        ctx.report("scan", ++done, total);
        if (*actual == want) continue;          // already as wanted
        if (want == recorded) continue;         // same in both versions: leave it (keeps local edits, like git)
        if (*actual != recorded) {              // unrecorded local change: never overwrite it
            dirty.push_back(p);
            continue;
        }
        changes.push_back(Change{p, want, *actual});
    }
    if (!dirty.empty()) {
        std::string list;
        for (std::size_t i = 0; i < dirty.size() && i < 10; ++i) list += (i ? ", " : "") + dirty[i];
        if (dirty.size() > 10) list += ", ...";
        return err(ErrorCode::conflict, "checkout would overwrite unrecorded changes in: " + list);
    }
    for (const auto& c : changes) {
        if (c.want && !I.store->contains(*c.want))
            return err(ErrorCode::not_found, "content of " + c.path + " in that version is not available on this device");
    }

    auto put_state = [&](const std::string& path, const std::optional<std::string>& hash) -> Status {
        if (!hash) return I.fs->exists(path) ? I.fs->remove(path) : Status{};
        auto bytes = I.store->get(*hash);
        CV_RETURN_IF_ERROR(bytes);
        return I.fs->write(path, *bytes);
    };
    auto rollback = [&](std::size_t upto) {
        for (std::size_t k = upto; k-- > 0;) {
            Status st = put_state(changes[k].path, changes[k].had);
            if (!st.ok()) log::error(kComponent, "checkout rollback failed for " + changes[k].path + ": " + st.message());
        }
    };
    ctx.report("restore", 0, changes.size());
    for (std::size_t i = 0; i < changes.size(); ++i) {
        Status st = ctx.check_cancel();
        if (st.ok()) st = put_state(changes[i].path, changes[i].want);
        if (!st.ok()) {
            rollback(i);
            return st.error();
        }
        ctx.report("restore", i + 1, changes.size());
    }

    const bool head_moves = I.tree->head_version_id() != version_id;
    auto moved = I.tree->checkout_version(version_id);
    CV_RETURN_IF_ERROR(moved);
    Status st = I.append_state({}, {});
    if (!st.ok()) {
        I.reload_after_failure();
        rollback(changes.size());
        return st.error();
    }
    if (head_moves) {  // stale undo/redo entries belong to the version we left
        I.engine->clear_stacks();
        I.persist_stacks();
    }
    return version_id;
}

Result<Json> Workspace::compare(const std::string& a_in, const std::string& b_in) const {
    std::lock_guard lock(impl_->mu);
    const Impl& I = *impl_;
    auto a = Uuid::parse(a_in);
    auto b = Uuid::parse(b_in);
    if (!a || !b) return err(ErrorCode::invalid_argument, "version ids must be UUIDs");
    auto relation = I.tree->relate(a->to_string(), b->to_string());
    CV_RETURN_IF_ERROR(relation);
    auto fa = I.files_at(a->to_string());
    CV_RETURN_IF_ERROR(fa);
    auto fb = I.files_at(b->to_string());
    CV_RETURN_IF_ERROR(fb);
    auto changes = graph::compare_file_maps(**fa, **fb);
    for (auto& c : changes) {
        if (c.status == graph::FileChangeStatus::unchanged || c.status == graph::FileChangeStatus::renamed) continue;
        auto load = [&](const std::optional<std::string>& h) -> std::optional<Bytes> {
            if (!h) return Bytes{};
            auto bytes = I.store->get(*h);
            if (!bytes.ok()) return std::nullopt;
            return std::move(*bytes);
        };
        auto old_b = load(c.old_hash);
        auto new_b = load(c.new_hash);
        if (!old_b || !new_b) continue;  // content not on this device: metadata only
        if (old_b->size() > kMaxDiffBytes || new_b->size() > kMaxDiffBytes) continue;
        graph::fill_text_diff(c, std::string_view(reinterpret_cast<const char*>(old_b->data()), old_b->size()),
                              std::string_view(reinterpret_cast<const char*>(new_b->data()), new_b->size()));
    }
    return graph::version_comparison_to_json(*relation, changes);
}

Result<RestoreResult> Workspace::restore(const std::string& version_in, const std::optional<std::string>& path,
                                         const LongOpContext& ctx) {
    std::lock_guard lock(impl_->mu);
    Impl& I = *impl_;
    auto vid = Uuid::parse(version_in);
    if (!vid) return err(ErrorCode::invalid_argument, "version id must be a UUID");
    const std::string version_id = vid->to_string();
    auto target = I.files_at(version_id, ctx);
    CV_RETURN_IF_ERROR(target);

    std::set<std::string> paths;
    if (path) {
        auto p = normalize_relative_path(*path);
        CV_RETURN_IF_ERROR(p);
        CV_RETURN_IF_ERROR(I.guard_path(*p));
        paths.insert(*p);
    } else {
        for (const auto& [p, h] : **target) paths.insert(p);
        auto listed = I.fs->scan_files(ctx, /*skip_links=*/true);
        CV_RETURN_IF_ERROR(listed);
        for (const auto& f : *listed) paths.insert(f.path);
    }

    RestoreResult out;
    std::uint64_t done = 0;
    const std::uint64_t total = paths.size();
    ctx.report("restore", 0, total);
    for (const auto& p : paths) {
        if (Status st = ctx.check_cancel(); !st.ok()) {
            if (!out.operations.empty()) I.persist_stacks();  // completed files stay recorded
            return st.error();
        }
        auto actual = I.current_hash(p);
        CV_RETURN_IF_ERROR(actual);
        auto it = (*target)->find(p);
        OperationRequest req;
        req.path = p;
        if (it != (*target)->end()) {
            if (*actual == it->second) { ctx.report("restore", ++done, total); continue; }
            req.kind = OperationKind::restore;
            req.restore_from_version_id = version_id;
        } else if (actual->has_value()) {
            req.kind = OperationKind::del;  // absent in that version
        } else {
            if (path) return err(ErrorCode::not_found, p + " exists neither in that version nor in the workspace");
            ctx.report("restore", ++done, total);
            continue;
        }
        auto op = I.engine->execute(req);
        if (!op.ok()) {
            if (!out.operations.empty()) I.persist_stacks();
            return op.error();
        }
        out.operations.push_back(I.ops.at(op->id));
        ctx.report("restore", ++done, total);
    }
    if (out.operations.empty())
        return err(ErrorCode::invalid_state, "Nothing to restore: the workspace already matches that version");
    I.persist_stacks();
    return out;
}

// ---- snapshots --------------------------------------------------------------

Result<SnapshotManifest> Workspace::snapshot(const LongOpContext& ctx) {
    std::lock_guard lock(impl_->mu);
    Impl& I = *impl_;
    CV_RETURN_IF_ERROR(ctx.check_cancel());
    // The latest pointer advances only after a complete manifest is durable.
    // Losing this advisory baseline must not prevent a new recovery snapshot.
    auto latest = I.manifests_dir() / "latest";
    std::optional<SnapshotManifest> previous;
    auto id = read_text(latest);
    if (id.ok() && Uuid::is_valid(*id)) {
        auto text = read_text(I.manifests_dir() / (*id + ".json"));
        if (text.ok()) {
            auto old = manifest_from_json(Json::parse(*text, nullptr, false));
            if (old.ok() && old->workspace_id == I.workspace_id && old->id == *id) previous = std::move(*old);
        }
    }
    auto m = create_snapshot(*I.fs, *I.store, I.workspace_id, I.tree->head_version_id(), ctx, {},
                             previous ? &*previous : nullptr);
    CV_RETURN_IF_ERROR(m);
    std::error_code ec;
    fs::create_directories(I.manifests_dir(), ec);
    if (ec) return err(ErrorCode::io_error, "cannot create manifests dir: " + ec.message());
    CV_RETURN_IF_ERROR(write_file_atomic(I.manifests_dir() / (m->id + ".json"), manifest_to_json(*m).dump(), I.opt.fsync));
    CV_RETURN_IF_ERROR(write_file_atomic(latest, m->id, I.opt.fsync));
    return m;
}

// ---- sync -------------------------------------------------------------------

Result<BlobInfo> Workspace::blob_info(std::string_view hash) const {
    std::lock_guard lock(impl_->mu);
    return impl_->store->blob_info(hash);
}

Result<Bytes> Workspace::export_blob(std::string_view hash) const {
    std::lock_guard lock(impl_->mu);
    return impl_->store->export_blob(hash);
}

Status Workspace::import_blob(std::string_view hash, const Bytes& blob) {
    std::lock_guard lock(impl_->mu);
    return impl_->store->import_blob(hash, blob);
}

std::vector<sync::QueuedOperation> Workspace::sync_pending(DeltaStats* stats) const {
    std::lock_guard lock(impl_->mu);
    return impl_->sync->pending(stats);
}

Result<std::size_t> Workspace::sync_ack(const std::vector<std::string>& ids, DeltaStats* stats,
                                        const std::unordered_set<std::string>* uploaded_hashes) {
    std::lock_guard lock(impl_->mu);
    return impl_->sync->ack(ids, stats, uploaded_hashes);
}

Result<sync::ImportResult> Workspace::sync_import(std::vector<Operation> ops) {
    std::lock_guard lock(impl_->mu);
    return impl_->sync->import_remote(std::move(ops));
}

bool Workspace::has_version(const std::string& version_id) const { return impl_->tree->has_version(version_id); }

// "Empty history" for the sync engine = only the implicit root, so a remote
// first operation (parent null) fast-forwards a device still at the root.
std::optional<std::string> Workspace::head_version() const { return impl_->parent_for_head(); }

Status Workspace::apply_remote(const Operation& op) {
    Impl& I = *impl_;
    if (op.workspace_id != I.workspace_id) return err(ErrorCode::invalid_argument, "operation from another workspace");
    std::string parent = op.parent_version_id.value_or(I.root_id);
    if (parent != I.tree->head_version_id()) return err(ErrorCode::invalid_state, "remote operation is not a fast-forward");
    for (const auto* p : {&op.path, op.new_path ? &*op.new_path : nullptr}) {
        if (!p) continue;
        auto canon = normalize_relative_path(*p);
        if (!canon.ok() || *canon != *p) return err(ErrorCode::integrity_failure, "remote operation has an invalid path");
        CV_RETURN_IF_ERROR(I.guard_path(*canon));
    }
    CV_RETURN_IF_ERROR(I.commit(op, /*local=*/false));

    // Best effort: mirror the change into the workspace when its content is on
    // this device and the file is exactly in the state the operation expects.
    // Import the needed blobs before calling sync_import to materialize them here.
    auto cur = I.current_hash(op.path);
    if (!cur.ok() || *cur != op.before_hash) {
        log::warn(kComponent, "remote change to " + op.path + " recorded in history; workspace file differs, not touched");
        return {};
    }
    Status st;
    switch (op.kind) {
        case OperationKind::create:
        case OperationKind::edit:
        case OperationKind::restore:
            if (op.after_hash && I.store->contains(*op.after_hash)) {
                auto bytes = I.store->get(*op.after_hash);
                st = bytes.ok() ? I.fs->write(op.path, *bytes) : Status(bytes.error());
            } else {
                log::info(kComponent, "content for remote change to " + op.path + " is not on this device yet");
            }
            break;
        case OperationKind::del:
            if (cur->has_value()) st = I.fs->remove(op.path);
            break;
        case OperationKind::rename:
        case OperationKind::move:
            if (op.new_path && cur->has_value() && !I.fs->exists(*op.new_path)) st = I.fs->rename(op.path, *op.new_path);
            break;
    }
    if (!st.ok()) log::warn(kComponent, "could not apply remote change to " + op.path + ": " + st.message());
    return {};
}

Result<Branch> Workspace::create_conflict_branch(const std::string& base_in, const std::vector<Operation>& chain) {
    Impl& I = *impl_;
    if (chain.empty()) return err(ErrorCode::invalid_argument, "empty conflict chain");
    const std::string base = base_in.empty() ? I.root_id : base_in;
    const Version* bv = I.tree->find_version(base);
    if (!bv) return err(ErrorCode::integrity_failure, "conflict base version is missing: " + base);

    // Validate the whole chain before touching the graph, so it cannot half-apply.
    std::string expect_parent = base;
    std::uint64_t last_lamport = bv->lamport;
    std::unordered_set<std::string> new_ids;
    std::vector<std::string> hashes;  // version_hash per chain element (CV-14)
    std::string parent_hash = *bv->version_hash;
    for (const auto& op : chain) {
        std::string parent = op.parent_version_id.value_or(I.root_id);
        if (&op == &chain.front() && !op.parent_version_id) parent = base;
        if (parent != expect_parent) return err(ErrorCode::integrity_failure, "conflict chain is not linear at " + op.id);
        if (op.lamport <= last_lamport) return err(ErrorCode::integrity_failure, "conflict chain lamport not increasing at " + op.id);
        if (I.tree->has_version(op.version_id) || !new_ids.insert(op.version_id).second)
            return err(ErrorCode::integrity_failure, "conflict chain repeats version " + op.version_id);
        for (const auto* p : {&op.path, op.new_path ? &*op.new_path : nullptr}) {
            if (!p) continue;
            auto canon = normalize_relative_path(*p);
            if (!canon.ok() || *canon != *p) return err(ErrorCode::integrity_failure, "remote operation has an invalid path");
        }
        Version probe;
        probe.id = op.version_id;
        probe.lamport = op.lamport;
        probe.operation_id = op.id;
        probe.operation_hash = operation_hash(op);
        std::string vh = compute_version_hash(probe, {parent_hash});
        if (op.version_hash && *op.version_hash != vh)
            return err(ErrorCode::integrity_failure, "remote operation " + op.id + " does not match its version_hash");
        hashes.push_back(vh);
        parent_hash = vh;
        expect_parent = op.version_id;
        last_lamport = op.lamport;
    }

    const std::string stem = "conflict-" + chain.front().device_id.substr(0, 8) + "-" + chain.front().version_id.substr(0, 8);
    std::string name = stem;
    for (int n = 2; I.tree->find_branch_by_name(name); ++n) name = stem + "-" + std::to_string(n);
    auto branch = I.tree->create_branch(name, base, BranchOrigin::conflict);
    CV_RETURN_IF_ERROR(branch);

    std::vector<Version> versions;
    std::vector<Operation> stored;
    std::string parent = base;
    for (std::size_t k = 0; k < chain.size(); ++k) {
        const Operation& op = chain[k];
        Version v;
        v.id = op.version_id;
        v.parent_ids = {parent};
        v.branch_id = branch->id;
        v.operation_id = op.id;
        v.label = label_for(op, I.ops);
        v.lamport = op.lamport;
        v.created_at = op.created_at;
        v.operation_hash = operation_hash(op);
        v.version_hash = hashes[k];
        auto r = I.tree->import_version(v);
        if (!r.ok()) {
            I.reload_after_failure();
            return r.error();
        }
        versions.push_back(*I.tree->find_version(v.id));
        Operation rec = op;
        rec.version_hash = hashes[k];
        I.ops[op.id] = rec;
        stored.push_back(std::move(rec));
        parent = op.version_id;
    }
    Status st = I.append_state(stored, versions);
    if (!st.ok()) {
        I.reload_after_failure();
        return st.error();
    }
    log::info(kComponent, "divergent remote history kept on branch " + name);
    return I.tree->get_branch(branch->id);
}

// ---- inspection -------------------------------------------------------------

Result<FileMap> Workspace::files_at(const std::string& version_id) const {
    std::lock_guard lock(impl_->mu);
    auto id = Uuid::parse(version_id);
    if (!id) return err(ErrorCode::invalid_argument, "version id must be a UUID");
    auto m = impl_->files_at(id->to_string());
    CV_RETURN_IF_ERROR(m);
    return **m;
}

Result<Operation> Workspace::operation(const std::string& operation_id) const {
    std::lock_guard lock(impl_->mu);
    auto it = impl_->ops.find(operation_id);
    if (it == impl_->ops.end()) return err(ErrorCode::not_found, "unknown operation: " + operation_id);
    return it->second;
}

std::string Workspace::head_version_id() const {
    std::lock_guard lock(impl_->mu);
    return impl_->tree->head_version_id();
}

std::size_t Workspace::version_count() const {
    std::lock_guard lock(impl_->mu);
    return impl_->tree->version_count();
}

Result<VerifyReport> Workspace::verify() const {
    std::lock_guard lock(impl_->mu);
    const Impl& I = *impl_;
    CV_RETURN_IF_ERROR(I.tree->validate());  // structure + VersionTree::verify_chain()
    VerifyReport rep;
    CV_RETURN_IF_ERROR(I.verify_links(&rep.versions, &rep.operations));
    return rep;
}

} // namespace chronovault
