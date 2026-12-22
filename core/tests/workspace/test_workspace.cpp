// Workspace (CV-06): ops + graph + snapshot + sync wired together on a real
// directory, with persistence across reopen.
#include "chronovault/integrity.h"
#include "chronovault/sha256.h"
#include "chronovault/workspace/workspace.h"
#include "chronovault/workspace/watcher.h"
#include "test_harness.h"

#include <atomic>
#include <chrono>
#include <filesystem>
#include <fstream>
#include <functional>
#include <sstream>

using namespace chronovault;
namespace fs = std::filesystem;

namespace {

struct TempDir {
    fs::path path;
    TempDir() {
        static std::atomic<int> n{0};
        auto t = std::chrono::steady_clock::now().time_since_epoch().count();
        path = fs::temp_directory_path() / ("cv-workspace-test-" + std::to_string(t) + "-" + std::to_string(n++));
        fs::create_directories(path);
    }
    ~TempDir() {
        std::error_code ec;
        fs::remove_all(path, ec);
    }
};

const std::string kDevA = "aaaaaaaa-0000-4000-8000-000000000001";
const std::string kDevB = "bbbbbbbb-0000-4000-8000-000000000002";
const std::string kWs = "11111111-2222-4333-8444-555555555555";

void write_file(const fs::path& p, const std::string& s) {
    fs::create_directories(p.parent_path());
    std::ofstream(p, std::ios::binary) << s;
}
std::string read_file(const fs::path& p) {
    std::ifstream in(p, std::ios::binary);
    std::ostringstream ss;
    ss << in.rdbuf();
    return ss.str();
}

OperationRequest req(OperationKind k, std::string path, std::optional<std::string> content = std::nullopt,
                     std::optional<std::string> new_path = std::nullopt) {
    OperationRequest r;
    r.kind = k;
    r.path = std::move(path);
    if (content) r.content_base64 = base64_encode(*content);
    r.new_path = std::move(new_path);
    return r;
}

/// A device: a workspace folder plus a state dir inside it (".chronovault").
struct Device {
    TempDir dir;
    std::string device_id;
    std::string workspace_id;
    std::unique_ptr<Workspace> ws;

    explicit Device(std::string dev = kDevA, std::string wsid = kWs) : device_id(std::move(dev)), workspace_id(std::move(wsid)) {}
    fs::path root() const { return dir.path / "work"; }
    Status open() {
        fs::create_directories(root());
        WorkspaceOptions o;
        o.root = root();
        o.state_dir = root() / ".chronovault";
        o.device_id = device_id;
        o.workspace_id = workspace_id;
        o.fsync = false;
        auto r = Workspace::open(o);
        if (!r.ok()) return r.error();
        ws = std::move(*r);
        return {};
    }
    void close() { ws.reset(); }
    std::string file(const std::string& p) const { return read_file(root() / p); }
    bool has(const std::string& p) const { return fs::exists(root() / p); }
};

std::string h(const std::string& s) { return content_hash(s); }

}  // namespace

CV_TEST(open_validates_arguments) {
    TempDir d;
    WorkspaceOptions o;
    o.root = d.path / "missing";
    o.state_dir = d.path / "state";
    o.device_id = kDevA;
    CV_CHECK(Workspace::open(o).code() == ErrorCode::not_found);
    fs::create_directories(o.root);
    o.device_id = "not-a-uuid";
    CV_CHECK(Workspace::open(o).code() == ErrorCode::invalid_argument);
    o.device_id = kDevA;
    o.workspace_id = "nope";
    CV_CHECK(Workspace::open(o).code() == ErrorCode::invalid_argument);
    o.workspace_id.clear();
    o.state_dir = o.root;
    CV_CHECK(Workspace::open(o).code() == ErrorCode::invalid_argument);
}

CV_TEST(fresh_workspace_has_deterministic_root_and_adopts_existing_files) {
    Device a;
    write_file(a.root() / "notes.md", "hello\n");
    write_file(a.root() / "src/main.cpp", "int main(){}\n");
    CV_REQUIRE(a.open().ok());
    CV_CHECK_EQ(a.ws->workspace_id(), kWs);
    CV_CHECK_EQ(a.ws->version_count(), std::size_t{3});  // root + two adopted files

    auto hist = a.ws->history_json();
    CV_CHECK_EQ(hist["versions"][0]["id"].get<std::string>(), root_version_id_for(kWs));
    auto files = a.ws->files_at(a.ws->head_version_id());
    CV_REQUIRE(files.ok());
    CV_CHECK_EQ(files->size(), std::size_t{2});
    CV_CHECK_EQ(files->at("notes.md"), h("hello\n"));
    // Adopted files are syncable history, but not undoable edits.
    CV_CHECK_EQ(a.ws->sync_pending().size(), std::size_t{2});
    CV_CHECK(!a.ws->stack_state().can_undo);

    // A second device of the same workspace derives the same root.
    Device b(kDevB);
    CV_REQUIRE(b.open().ok());
    CV_CHECK_EQ(b.ws->history_json()["versions"][0]["id"], hist["versions"][0]["id"]);
}

CV_TEST(state_dir_is_invisible_and_protected) {
    Device a;
    CV_REQUIRE(a.open().ok());
    CV_CHECK(a.ws->files_at(a.ws->head_version_id())->empty());
    CV_CHECK(a.ws->execute(req(OperationKind::create, ".chronovault/evil", "x")).code() == ErrorCode::path_outside_workspace);
    CV_REQUIRE(a.ws->execute(req(OperationKind::create, "ok.txt", "x")).ok());
    CV_CHECK(a.ws->execute(req(OperationKind::rename, "ok.txt", std::nullopt, ".chronovault/x")).code() ==
             ErrorCode::path_outside_workspace);
}

CV_TEST(operations_create_linked_versions_and_queue_for_sync) {
    Device a;
    CV_REQUIRE(a.open().ok());
    auto root = a.ws->head_version_id();
    auto c = a.ws->execute(req(OperationKind::create, "a.txt", "one"));
    CV_REQUIRE(c.ok());
    // Contract: the first operation of a workspace has a null parent (the root is client-only).
    CV_CHECK(!c->parent_version_id.has_value());
    CV_CHECK_EQ(a.ws->history_json()["versions"][1]["parent_ids"][0].get<std::string>(), root);
    CV_CHECK_EQ(a.ws->head_version_id(), c->version_id);
    auto e = a.ws->execute(req(OperationKind::edit, "a.txt", "two"));
    CV_REQUIRE(e.ok());
    CV_CHECK(e->parent_version_id == std::optional<std::string>(c->version_id));
    CV_CHECK(e->lamport > c->lamport);
    CV_CHECK_EQ(a.ws->sync_pending().size(), std::size_t{2});

    auto at_c = a.ws->files_at(c->version_id);
    CV_REQUIRE(at_c.ok());
    CV_CHECK_EQ(at_c->at("a.txt"), h("one"));
    CV_CHECK_EQ(a.ws->files_at(e->version_id)->at("a.txt"), h("two"));
    CV_CHECK(a.ws->verify().ok());
}

CV_TEST(undo_redo_are_recorded_versions) {
    Device a;
    CV_REQUIRE(a.open().ok());
    CV_REQUIRE(a.ws->execute(req(OperationKind::create, "a.txt", "one")).ok());
    auto e = a.ws->execute(req(OperationKind::edit, "a.txt", "two"));
    CV_REQUIRE(e.ok());
    auto u = a.ws->undo();
    CV_REQUIRE(u.ok());
    CV_CHECK(u->reverts_operation_id == std::optional<std::string>(e->id));
    CV_CHECK_EQ(a.file("a.txt"), std::string("one"));
    CV_CHECK_EQ(a.ws->version_count(), std::size_t{4});
    auto r = a.ws->redo();
    CV_REQUIRE(r.ok());
    CV_CHECK_EQ(a.file("a.txt"), std::string("two"));
    CV_CHECK_EQ(a.ws->sync_pending().size(), std::size_t{4});
}

CV_TEST(everything_survives_reopen) {
    Device a;
    CV_REQUIRE(a.open().ok());
    CV_REQUIRE(a.ws->execute(req(OperationKind::create, "a.txt", "one")).ok());
    CV_REQUIRE(a.ws->execute(req(OperationKind::edit, "a.txt", "two")).ok());
    CV_REQUIRE(a.ws->undo().ok());
    CV_REQUIRE(a.ws->create_branch("experiment", "").ok());
    auto before = a.ws->history_json();
    auto stacks = to_json(a.ws->stack_state());
    auto pending = a.ws->sync_pending().size();
    a.close();

    CV_REQUIRE(a.open().ok());
    CV_CHECK_EQ(a.ws->history_json(), before);
    CV_CHECK_EQ(to_json(a.ws->stack_state()), stacks);
    CV_CHECK_EQ(a.ws->sync_pending().size(), pending);
    CV_REQUIRE(a.ws->redo().ok());  // redo still works after restart
    CV_CHECK_EQ(a.file("a.txt"), std::string("two"));
    CV_CHECK(a.ws->verify().ok());
}

CV_TEST(journal_replay_and_checkpoints_agree) {
    Device a;
    fs::create_directories(a.root());
    WorkspaceOptions o;
    o.root = a.root();
    o.state_dir = a.root() / ".chronovault";
    o.device_id = kDevA;
    o.fsync = false;
    o.checkpoint_every = 3;  // force several checkpoints in between
    std::string last_head;
    Json before;
    {
        auto ws = Workspace::open(o);
        CV_REQUIRE(ws.ok());
        for (int i = 0; i < 10; ++i) CV_REQUIRE((*ws)->execute(req(OperationKind::create, "f" + std::to_string(i), "x")).ok());
        before = (*ws)->history_json();
    }
    auto ws = Workspace::open(o);
    CV_REQUIRE(ws.ok());
    CV_CHECK_EQ((*ws)->history_json(), before);
}

CV_TEST(torn_journal_tail_is_dropped) {
    Device a;
    CV_REQUIRE(a.open().ok());
    CV_REQUIRE(a.ws->execute(req(OperationKind::create, "a.txt", "one")).ok());
    auto good = a.ws->history_json();
    a.close();  // checkpoint written, journal empty
    // A crash in the middle of the next journal write leaves a line without '\n'.
    {
        std::ofstream j(a.root() / ".chronovault" / "history.journal", std::ios::app | std::ios::binary);
        j << "{\"t\":\"state\",\"versions\":[{\"id\":";
    }
    CV_REQUIRE(a.open().ok());
    CV_CHECK_EQ(a.ws->history_json(), good);
    CV_CHECK(a.ws->verify().ok());
    CV_REQUIRE(a.ws->execute(req(OperationKind::create, "b.txt", "two")).ok());  // journal usable again
}

CV_TEST(corrupt_journal_line_is_an_integrity_failure) {
    Device a;
    CV_REQUIRE(a.open().ok());
    a.close();
    {
        std::ofstream j(a.root() / ".chronovault" / "history.journal", std::ios::app | std::ios::binary);
        j << "this is not json\n";
    }
    CV_CHECK(a.open().code() == ErrorCode::integrity_failure);
}

CV_TEST(restore_single_file_and_missing_file) {
    Device a;
    CV_REQUIRE(a.open().ok());
    auto c = a.ws->execute(req(OperationKind::create, "a.txt", "one"));
    CV_REQUIRE(c.ok());
    CV_REQUIRE(a.ws->execute(req(OperationKind::edit, "a.txt", "two")).ok());
    CV_REQUIRE(a.ws->execute(req(OperationKind::create, "b.txt", "b")).ok());

    auto r = a.ws->restore(c->version_id, std::string("a.txt"));
    CV_REQUIRE(r.ok());
    CV_CHECK_EQ(r->operations.size(), std::size_t{1});
    CV_CHECK(r->operations[0].kind == OperationKind::restore);
    CV_CHECK_EQ(a.file("a.txt"), std::string("one"));
    // b.txt did not exist in that version: restoring it means deleting it (recorded, undoable).
    auto rb = a.ws->restore(c->version_id, std::string("b.txt"));
    CV_REQUIRE(rb.ok());
    CV_CHECK(rb->operations[0].kind == OperationKind::del);
    CV_CHECK(!a.has("b.txt"));
    CV_REQUIRE(a.ws->undo().ok());
    CV_CHECK_EQ(a.file("b.txt"), std::string("b"));
    // Already identical -> invalid_state; absent everywhere -> not_found.
    CV_CHECK(a.ws->restore(c->version_id, std::string("a.txt")).code() == ErrorCode::invalid_state);
    CV_CHECK(a.ws->restore(c->version_id, std::string("zzz")).code() == ErrorCode::not_found);
    CV_CHECK(a.ws->restore("00000000-0000-4000-8000-000000000000", std::nullopt).code() == ErrorCode::not_found);
}

CV_TEST(restore_whole_workspace_records_one_operation_per_file) {
    Device a;
    CV_REQUIRE(a.open().ok());
    CV_REQUIRE(a.ws->execute(req(OperationKind::create, "a.txt", "one")).ok());
    auto v1 = a.ws->execute(req(OperationKind::create, "b.txt", "b1"));
    CV_REQUIRE(v1.ok());
    CV_REQUIRE(a.ws->execute(req(OperationKind::edit, "a.txt", "two")).ok());
    CV_REQUIRE(a.ws->execute(req(OperationKind::del, "b.txt")).ok());
    CV_REQUIRE(a.ws->execute(req(OperationKind::create, "c.txt", "c")).ok());

    std::vector<std::string> phases;
    LongOpContext ctx;
    ctx.progress = [&](std::string_view p, std::uint64_t, std::uint64_t) { phases.emplace_back(p); };
    auto r = a.ws->restore(v1->version_id, std::nullopt, ctx);
    CV_REQUIRE(r.ok());
    CV_CHECK_EQ(r->operations.size(), std::size_t{3});  // a edited back, b recreated, c deleted
    CV_CHECK_EQ(a.file("a.txt"), std::string("one"));
    CV_CHECK_EQ(a.file("b.txt"), std::string("b1"));
    CV_CHECK(!a.has("c.txt"));
    CV_CHECK(!phases.empty() && phases.front() == "restore");
    CV_CHECK(a.ws->restore(v1->version_id, std::nullopt).code() == ErrorCode::invalid_state);
}

CV_TEST(checkout_restores_files_moves_head_and_branches_on_commit) {
    Device a;
    CV_REQUIRE(a.open().ok());
    auto v1 = a.ws->execute(req(OperationKind::create, "a.txt", "one"));
    CV_REQUIRE(v1.ok());
    CV_REQUIRE(a.ws->execute(req(OperationKind::edit, "a.txt", "two")).ok());
    CV_REQUIRE(a.ws->execute(req(OperationKind::create, "b.txt", "b")).ok());
    auto tip = a.ws->head_version_id();

    auto co = a.ws->checkout(v1->version_id);
    CV_REQUIRE(co.ok());
    CV_CHECK_EQ(a.file("a.txt"), std::string("one"));
    CV_CHECK(!a.has("b.txt"));
    CV_CHECK_EQ(a.ws->head_version_id(), v1->version_id);
    CV_CHECK(!a.ws->stack_state().can_undo);  // stacks cleared on head move

    // Committing on an old version never overwrites the branch: a new one appears.
    auto main_id = a.ws->history_json()["current_branch"].get<std::string>();
    CV_REQUIRE(a.ws->execute(req(OperationKind::edit, "a.txt", "alt")).ok());
    auto hist = a.ws->history_json();
    CV_CHECK(hist["current_branch"].get<std::string>() != main_id);
    CV_CHECK_EQ(hist["branches"].size(), std::size_t{2});

    // And back to the old tip.
    CV_REQUIRE(a.ws->checkout(tip).ok());
    CV_CHECK_EQ(a.file("a.txt"), std::string("two"));
    CV_CHECK_EQ(a.file("b.txt"), std::string("b"));
    CV_CHECK(a.ws->verify().ok());
}

CV_TEST(checkout_refuses_to_overwrite_unrecorded_changes) {
    Device a;
    CV_REQUIRE(a.open().ok());
    auto v1 = a.ws->execute(req(OperationKind::create, "a.txt", "one"));
    CV_REQUIRE(v1.ok());
    CV_REQUIRE(a.ws->execute(req(OperationKind::edit, "a.txt", "two")).ok());
    auto head = a.ws->head_version_id();
    write_file(a.root() / "a.txt", "precious unsaved work");
    CV_CHECK(a.ws->checkout(v1->version_id).code() == ErrorCode::conflict);
    CV_CHECK_EQ(a.file("a.txt"), std::string("precious unsaved work"));
    CV_CHECK_EQ(a.ws->head_version_id(), head);
    // An untracked file in the way is protected as well.
    write_file(a.root() / "a.txt", "two");
    CV_REQUIRE(a.ws->execute(req(OperationKind::del, "a.txt")).ok());
    write_file(a.root() / "a.txt", "untracked newcomer");
    CV_CHECK(a.ws->checkout(v1->version_id).code() == ErrorCode::conflict);
    CV_CHECK_EQ(a.file("a.txt"), std::string("untracked newcomer"));
}

CV_TEST(checkout_carries_local_edits_to_files_it_does_not_change) {
    Device a;
    CV_REQUIRE(a.open().ok());
    CV_REQUIRE(a.ws->execute(req(OperationKind::create, "shared.txt", "same")).ok());
    auto v1 = a.ws->execute(req(OperationKind::create, "a.txt", "one"));
    CV_REQUIRE(v1.ok());
    CV_REQUIRE(a.ws->execute(req(OperationKind::edit, "a.txt", "two")).ok());
    write_file(a.root() / "shared.txt", "local work in progress");
    CV_REQUIRE(a.ws->checkout(v1->version_id).ok());
    CV_CHECK_EQ(a.file("a.txt"), std::string("one"));
    CV_CHECK_EQ(a.file("shared.txt"), std::string("local work in progress"));
}

CV_TEST(checkout_cancelled_during_writes_rolls_back) {
    Device a;
    CV_REQUIRE(a.open().ok());
    auto root = a.ws->head_version_id();
    for (int i = 0; i < 5; ++i) CV_REQUIRE(a.ws->execute(req(OperationKind::create, "f" + std::to_string(i), "x")).ok());
    auto head = a.ws->head_version_id();
    CancelToken tok;
    LongOpContext ctx;
    ctx.cancel = &tok;
    ctx.progress = [&](std::string_view phase, std::uint64_t done, std::uint64_t) {
        if (phase == "restore" && done == 2) tok.cancel();
    };
    CV_CHECK(a.ws->checkout(root, ctx).code() == ErrorCode::cancelled);
    CV_CHECK_EQ(a.ws->head_version_id(), head);
    for (int i = 0; i < 5; ++i) CV_CHECK(a.has("f" + std::to_string(i)));
}

CV_TEST(compare_reports_line_diffs) {
    Device a;
    CV_REQUIRE(a.open().ok());
    auto v1 = a.ws->execute(req(OperationKind::create, "a.txt", "l1\nl2\nl3\n"));
    CV_REQUIRE(v1.ok());
    auto v2 = a.ws->execute(req(OperationKind::edit, "a.txt", "l1\nL2\nl3\n"));
    CV_REQUIRE(v2.ok());
    auto cmp = a.ws->compare(v1->version_id, v2->version_id);
    CV_REQUIRE(cmp.ok());
    CV_CHECK_EQ((*cmp)["from_version_id"].get<std::string>(), v1->version_id);
    CV_CHECK_EQ((*cmp)["common_ancestor_id"].get<std::string>(), v1->version_id);
    CV_REQUIRE((*cmp)["files"].size() == 1);
    const auto& f = (*cmp)["files"][0];
    CV_CHECK_EQ(f["status"].get<std::string>(), std::string("modified"));
    CV_REQUIRE(f.contains("hunks"));
    auto lines = f["hunks"][0]["lines"];
    CV_CHECK(std::find(lines.begin(), lines.end(), Json("-l2")) != lines.end());
    CV_CHECK(std::find(lines.begin(), lines.end(), Json("+L2")) != lines.end());
}

CV_TEST(snapshot_is_persisted_and_bound_to_head) {
    Device a;
    write_file(a.root() / "big.bin", std::string(200000, 'z'));
    CV_REQUIRE(a.open().ok());
    auto m = a.ws->snapshot();
    CV_REQUIRE(m.ok());
    CV_CHECK(m->version_id == std::optional<std::string>(a.ws->head_version_id()));
    CV_CHECK_EQ(m->entries.size(), std::size_t{1});
    CV_CHECK(fs::exists(a.root() / ".chronovault" / "manifests" / (m->id + ".json")));
    CancelToken tok;
    tok.cancel();
    LongOpContext ctx;
    ctx.cancel = &tok;
    CV_CHECK(a.ws->snapshot(ctx).code() == ErrorCode::cancelled);
}

CV_TEST(two_devices_fast_forward_and_conflict_branch) {
    Device a(kDevA), b(kDevB);
    CV_REQUIRE(a.open().ok());
    CV_REQUIRE(b.open().ok());

    // A works; B imports A's operations: a plain fast-forward.
    CV_REQUIRE(a.ws->execute(req(OperationKind::create, "a.txt", "from A")).ok());
    std::vector<Operation> a_ops;
    for (const auto& q : a.ws->sync_pending()) a_ops.push_back(q.operation);
    auto imp = b.ws->sync_import(a_ops);
    CV_REQUIRE(imp.ok());
    CV_CHECK_EQ(imp->imported, std::size_t{1});
    CV_CHECK(imp->conflict_branches.empty());
    CV_CHECK_EQ(b.ws->head_version_id(), a.ws->head_version_id());
    CV_CHECK_EQ(b.ws->files_at(b.ws->head_version_id())->at("a.txt"), h("from A"));
    // Content is not transferred by the ABI yet: B's working file is left alone.
    CV_CHECK(!b.has("a.txt"));
    // Re-import is a no-op.
    CV_CHECK_EQ(b.ws->sync_import(a_ops)->imported, std::size_t{0});

    // Both diverge from the shared head.
    CV_REQUIRE(a.ws->sync_ack({a_ops[0].id}).ok());
    CV_REQUIRE(a.ws->execute(req(OperationKind::create, "only-a.txt", "A")).ok());
    CV_REQUIRE(b.ws->execute(req(OperationKind::create, "only-b.txt", "B")).ok());
    auto b_head = b.ws->head_version_id();
    std::vector<Operation> new_a;
    for (const auto& q : a.ws->sync_pending()) new_a.push_back(q.operation);
    CV_REQUIRE(new_a.size() == 1);
    auto conflict = b.ws->sync_import(new_a);
    CV_REQUIRE(conflict.ok());
    CV_REQUIRE(conflict->conflict_branches.size() == 1);
    const Branch& cb = conflict->conflict_branches[0];
    CV_CHECK(cb.origin == BranchOrigin::conflict);
    CV_CHECK_EQ(cb.head_version_id, new_a[0].version_id);
    CV_CHECK_EQ(b.ws->head_version_id(), b_head);  // local work untouched
    CV_CHECK(b.has("only-b.txt"));
    CV_CHECK(b.ws->verify().ok());

    // The conflict branch survives a restart.
    b.close();
    CV_REQUIRE(b.open().ok());
    bool found = false;
    const Json hist_b = b.ws->history_json();
    for (const auto& br : hist_b["branches"])
        if (br["id"] == cb.id) found = true;
    CV_CHECK(found);
}

CV_TEST(remote_ops_from_other_workspace_rejected) {
    Device a(kDevA), b(kDevB, "99999999-2222-4333-8444-555555555555");
    CV_REQUIRE(a.open().ok());
    CV_REQUIRE(b.open().ok());
    CV_REQUIRE(a.ws->execute(req(OperationKind::create, "a.txt", "x")).ok());
    std::vector<Operation> ops;
    for (const auto& q : a.ws->sync_pending()) ops.push_back(q.operation);
    CV_CHECK(b.ws->sync_import(ops).code() == ErrorCode::invalid_argument);
}

CV_TEST(state_dir_bound_to_one_workspace) {
    Device a;
    CV_REQUIRE(a.open().ok());
    a.close();
    a.workspace_id = "99999999-2222-4333-8444-555555555555";
    CV_CHECK(a.open().code() == ErrorCode::invalid_argument);
    a.workspace_id.clear();
    CV_REQUIRE(a.open().ok());
    CV_CHECK_EQ(a.ws->workspace_id(), kWs);
}

CV_TEST(undo_after_external_change_is_a_conflict) {
    Device a(kDevA);
    CV_REQUIRE(a.open().ok());
    CV_REQUIRE(a.ws->execute(req(OperationKind::create, "a.txt", "v1")).ok());
    // The file changes underneath (e.g. external editor) -> undo must not clobber it.
    write_file(a.root() / "a.txt", "external");
    CV_CHECK(a.ws->undo().code() == ErrorCode::conflict);
    CV_CHECK_EQ(a.file("a.txt"), std::string("external"));
}

// ---- CV-14 tamper-evident history --------------------------------------------

namespace {
/// Rewrites the history checkpoint with `edit` applied (models on-disk tampering).
void tamper_checkpoint(const Device& d, const std::function<void(Json&)>& edit) {
    auto p = d.root() / ".chronovault" / "history.json";
    Json j = Json::parse(read_file(p));
    edit(j);
    std::ofstream(p, std::ios::binary | std::ios::trunc) << j.dump();
}
}  // namespace

CV_TEST(operations_and_versions_carry_hashes) {
    Device a;
    CV_REQUIRE(a.open().ok());
    auto op = a.ws->execute(req(OperationKind::create, "a.txt", "one"));
    CV_REQUIRE(op.ok());
    CV_REQUIRE(op->version_hash.has_value());
    auto hist = a.ws->history_json();
    for (const auto& v : hist["versions"]) {
        CV_CHECK(v.contains("version_hash"));
        if (!v["parent_ids"].empty()) CV_CHECK(v.contains("operation_hash"));
    }
    CV_CHECK_EQ(hist["versions"][1]["version_hash"].get<std::string>(), *op->version_hash);
    CV_CHECK_EQ(hist["versions"][1]["operation_hash"].get<std::string>(), operation_hash(*op));
    // The queued (to be pushed) record carries the claim too.
    CV_CHECK(a.ws->sync_pending().front().operation.version_hash == op->version_hash);
    auto rep = a.ws->verify();
    CV_REQUIRE(rep.ok());
    CV_CHECK_EQ(rep->versions, std::size_t{2});
    CV_CHECK_EQ(rep->operations, std::size_t{1});
}

CV_TEST(devices_compute_identical_hashes) {
    Device a(kDevA), b(kDevB);
    CV_REQUIRE(a.open().ok());
    CV_REQUIRE(b.open().ok());
    CV_CHECK_EQ(a.ws->history_json()["versions"][0]["version_hash"], b.ws->history_json()["versions"][0]["version_hash"]);
    CV_REQUIRE(a.ws->execute(req(OperationKind::create, "a.txt", "x")).ok());
    CV_REQUIRE(a.ws->execute(req(OperationKind::edit, "a.txt", "y")).ok());
    std::vector<Operation> ops;
    for (const auto& q : a.ws->sync_pending()) ops.push_back(q.operation);
    CV_REQUIRE(b.ws->sync_import(ops).ok());
    // Same ids and hashes on both devices (the root's created_at is local and not hashed).
    auto chain = [](const Json& hist) {
        std::vector<std::pair<std::string, std::string>> out;
        for (const auto& v : hist["versions"]) out.emplace_back(v["id"], v["version_hash"]);
        return out;
    };
    CV_CHECK(chain(b.ws->history_json()) == chain(a.ws->history_json()));
    CV_CHECK(b.ws->verify().ok());
}

CV_TEST(tampered_operation_is_detected_on_open) {
    Device a;
    CV_REQUIRE(a.open().ok());
    CV_REQUIRE(a.ws->execute(req(OperationKind::create, "a.txt", "one")).ok());
    CV_REQUIRE(a.ws->execute(req(OperationKind::edit, "a.txt", "two")).ok());
    a.close();
    tamper_checkpoint(a, [](Json& j) { j["operations"][0]["path"] = "innocent.txt"; });
    auto st = a.open();
    CV_CHECK(st.code() == ErrorCode::integrity_failure);
    CV_CHECK(st.message().find("modified") != std::string::npos);
}

CV_TEST(tampered_version_link_or_hash_is_detected_on_open) {
    Device a;
    CV_REQUIRE(a.open().ok());
    CV_REQUIRE(a.ws->execute(req(OperationKind::create, "a.txt", "one")).ok());
    CV_REQUIRE(a.ws->execute(req(OperationKind::edit, "a.txt", "two")).ok());
    a.close();
    tamper_checkpoint(a, [](Json& j) {
        auto& v = j["tree"]["versions"][2];
        v["lamport"] = v["lamport"].get<std::uint64_t>() + 5;  // rewrite history
    });
    CV_CHECK(a.open().code() == ErrorCode::integrity_failure);
}

CV_TEST(forged_remote_claims_are_rejected_without_side_effects) {
    Device a(kDevA), b(kDevB);
    CV_REQUIRE(a.open().ok());
    CV_REQUIRE(b.open().ok());
    CV_REQUIRE(a.ws->execute(req(OperationKind::create, "a.txt", "x")).ok());
    std::vector<Operation> ops;
    for (const auto& q : a.ws->sync_pending()) ops.push_back(q.operation);

    // Fast-forward path: the op's content was altered in transit, claim kept.
    auto forged = ops;
    forged[0].path = "evil.txt";
    auto before = b.ws->history_json();
    CV_CHECK(b.ws->sync_import(forged).code() == ErrorCode::integrity_failure);
    CV_CHECK_EQ(b.ws->history_json(), before);

    // Conflict path: B diverged first, then receives a forged chain.
    Device c(kDevB), d(kDevA);
    CV_REQUIRE(c.open().ok());
    CV_REQUIRE(d.open().ok());
    CV_REQUIRE(c.ws->execute(req(OperationKind::create, "c.txt", "c")).ok());
    CV_REQUIRE(d.ws->execute(req(OperationKind::create, "d.txt", "d")).ok());
    std::vector<Operation> dops;
    for (const auto& q : d.ws->sync_pending()) dops.push_back(q.operation);
    dops[0].after_hash = content_hash(std::string("not what was written"));
    auto before_c = c.ws->history_json();
    CV_CHECK(c.ws->sync_import(dops).code() == ErrorCode::integrity_failure);
    CV_CHECK_EQ(c.ws->history_json(), before_c);
    CV_CHECK(c.ws->verify().ok());
}

namespace {
struct FakeWatcher final : IWorkspaceWatcher {
    std::vector<WatchEvent> events;
    int polls = 0;
    bool rescan = false;
    fs::path observed_root;

    Result<std::vector<WatchEvent>> poll(const LocalWorkspaceFs& fs, bool full_scan, const CancelToken&) override {
        ++polls;
        rescan = full_scan;
        observed_root = fs.root();
        std::vector<WatchEvent> out;
        out.swap(events);
        return out;
    }
};
} // namespace

CV_TEST(watcher_coalesces_saves_and_preserves_undo_history) {
    using namespace std::chrono_literals;
    Device d;
    write_file(d.root() / "notes", "v1");
    CV_REQUIRE(d.open().ok());
    auto fake = std::make_unique<FakeWatcher>();
    auto* events = fake.get();
    CaptureOptions opts;
    opts.debounce = 100ms;
    AutoCapture capture(*d.ws, opts, std::move(fake));
    auto t = AutoCapture::Clock::time_point{};
    write_file(d.root() / "notes", "v2");
    events->events = {{"notes"}, {"notes"}, {"../outside"}, {"/absolute"}, {"a/../b"}, {".chronovault/history.json"},
                      {"nested/.chronovault/secret"}, {"~$doc"}, {"tool.TMP"}, {"test.swp"}, {".cvtmp-write"}, {"x~"}};
    CV_REQUIRE(capture.poll(t).ok());
    CV_CHECK(events->rescan);
    CV_CHECK_EQ(events->observed_root, fs::canonical(d.root()));
    CV_CHECK_EQ(capture.status().pending, std::size_t{1});
    write_file(d.root() / "notes", "final");
    auto modified = fs::last_write_time(d.root() / "notes");
    events->events = {{"notes", true}, {"notes"}};
    CV_REQUIRE(capture.poll(t + 90ms).ok());
    CV_REQUIRE(capture.poll(t + 180ms).ok());
    CV_CHECK_EQ(d.ws->version_count(), std::size_t{2});
    CV_REQUIRE(capture.poll(t + 190ms).ok());
    CV_CHECK_EQ(capture.status().captured, 1u);
    CV_CHECK_EQ(fs::last_write_time(d.root() / "notes"), modified);
    auto queue = d.ws->sync_pending();
    CV_REQUIRE(queue.size() == 2);
    const auto& op = queue.back().operation;
    CV_CHECK(op.kind == OperationKind::edit);
    CV_CHECK(op.before_hash == h("v1") && op.after_hash == h("final"));
    CV_CHECK(op.version_hash.has_value());
    CV_REQUIRE(d.ws->undo().ok());
    CV_CHECK_EQ(d.file("notes"), "v1");
    // A notification for the engine's own write must not invalidate redo.
    events->events = {{"notes"}};
    CV_REQUIRE(capture.poll(t + 200ms).ok());
    CV_REQUIRE(capture.poll(t + 300ms).ok());
    CV_CHECK_EQ(capture.status().captured, 1u);
    CV_REQUIRE(d.ws->redo().ok());
    CV_CHECK_EQ(d.file("notes"), "final");
    CV_CHECK(d.ws->verify().ok());
}

CV_TEST(portable_watcher_pause_rescan_limits_and_deletion) {
    using namespace std::chrono_literals;
    Device d;
    CV_REQUIRE(d.open().ok());
    CaptureOptions opts;
    opts.poll_interval = 10ms;
    opts.debounce = 0ms;
    opts.rescan_interval = 100ms;
    opts.max_file_bytes = 10;
    {
        AutoCapture capture(*d.ws, opts);
        auto t = AutoCapture::Clock::time_point{};
        CV_REQUIRE(capture.poll(t).ok());
        capture.pause();
        write_file(d.root() / "new", "v1");
        write_file(d.root() / "large", std::string(11, 'x'));
        write_file(d.root() / "nested/.chronovault/state", "secret");
        write_file(d.root() / "a.swp", "temp");
        write_file(d.root() / ".cvtmp-lock", "temp");
        write_file(d.dir.path / "outside", "external");
        std::error_code ec;
        fs::create_symlink(d.dir.path / "outside", d.root() / "link", ec);
        fs::create_symlink(d.root() / ".chronovault/config.json", d.root() / "alias", ec);
        CV_REQUIRE(capture.poll(t + 50ms).ok());
        CV_CHECK_EQ(d.ws->version_count(), std::size_t{1});
        capture.resume();
        CV_REQUIRE(capture.poll(t + 60ms).ok());
        CV_REQUIRE(d.ws->sync_pending().size() == 1);
        CV_CHECK_EQ(d.ws->sync_pending().front().operation.path, "new");
        CV_CHECK(d.ws->sync_pending().front().operation.kind == OperationKind::create);
        CV_CHECK_EQ(capture.status().skipped, 1u);

        // An editor preserved both mtime and size. The periodic scan still finds it.
        auto modified = fs::last_write_time(d.root() / "new");
        write_file(d.root() / "new", "v2");
        fs::last_write_time(d.root() / "new", modified);
        CV_REQUIRE(capture.poll(t + 90ms).ok());
        CV_CHECK_EQ(capture.status().captured, 1u);
        CV_REQUIRE(capture.poll(t + 165ms).ok());
        CV_CHECK_EQ(capture.status().captured, 2u);
        fs::remove(d.root() / "new");
        CV_REQUIRE(capture.poll(t + 180ms).ok());
        CV_CHECK_EQ(capture.status().captured, 3u);
        CV_CHECK(d.ws->sync_pending().back().operation.kind == OperationKind::del);
    }
    d.close();
    CV_REQUIRE(d.open().ok());
    CV_REQUIRE(d.ws->undo().ok());
    CV_CHECK_EQ(d.file("new"), "v2");
    CV_CHECK(d.ws->verify().ok());
}

CV_TEST(project_watcher_prioritizes_external_edits_over_content_checks) {
    using namespace std::chrono_literals;
    Device d;
    for (auto name : {"a", "b", "c", "lib/main.dart"}) write_file(d.root() / name, "before");
    for (auto name : {".git/HEAD", "app/.dart_tool/config", "build-debug/log", "app/build/product",
                      "node_modules/package/index.js", "ios/Pods/dep", "target/release/output"})
        write_file(d.root() / name, "ignored");
    std::error_code ec;
    fs::create_symlink(d.root() / "build-debug/log", d.root() / "alias", ec);
    CV_REQUIRE(d.open().ok());
    CV_CHECK_EQ(d.ws->sync_pending().size(), std::size_t{4});
    CaptureOptions opts;
    opts.debounce = 10ms;
    opts.max_files_per_poll = 1;
    AutoCapture capture(*d.ws, opts);
    auto t = AutoCapture::Clock::time_point{};
    CV_REQUIRE(capture.poll(t).ok());
    CV_CHECK_EQ(capture.status().pending, std::size_t{4});
    write_file(d.root() / "lib/main.dart", "after");
    write_file(d.root() / "app/.gradle/cache", "ignored");
    CV_REQUIRE(capture.poll(t + 10ms).ok());
    CV_REQUIRE(capture.poll(t + 20ms).ok());
    CV_REQUIRE(capture.status().captured == 1);
    const auto stacks = d.ws->stack_state();
    CV_REQUIRE(stacks.undo.size() == 1);
    CV_CHECK_EQ(stacks.undo.front().path, "lib/main.dart");
    CV_CHECK(stacks.undo.front().kind == OperationKind::edit);
    CV_CHECK_EQ(d.ws->sync_pending().back().operation.id, stacks.undo.front().id);
    CV_CHECK_EQ(capture.status().pending, std::size_t{2});
}

CV_TEST(watcher_rescans_do_not_starve_debounced_changes) {
    using namespace std::chrono_literals;
    Device d;
    CV_REQUIRE(d.open().ok());
    CaptureOptions opts;
    opts.poll_interval = opts.rescan_interval = 50ms;
    opts.debounce = 20ms;
    opts.max_files_per_poll = 1;
    AutoCapture capture(*d.ws, opts);
    for (auto name : {"a", "b", "c"}) write_file(d.root() / name, name);
    auto t = AutoCapture::Clock::time_point{};
    for (int i = 0; i < 4; ++i) CV_REQUIRE(capture.poll(t + 50ms * i).ok());
    CV_CHECK_EQ(capture.status().captured, 3u);
}

CV_TEST(watcher_does_not_delete_metadata_only_remote_files) {
    Device a(kDevA), b(kDevB);
    CV_REQUIRE(a.open().ok() && b.open().ok());
    auto created = a.ws->execute(req(OperationKind::create, "remote", "abc"));
    CV_REQUIRE(created.ok());
    CV_REQUIRE(b.ws->sync_import({*created}).ok());
    CaptureOptions options;
    options.debounce = std::chrono::milliseconds(0);
    AutoCapture capture(*b.ws, options);
    CV_REQUIRE(capture.poll(AutoCapture::Clock::now()).ok());
    CV_CHECK(!b.has("remote"));
    CV_CHECK(b.ws->sync_pending().empty());
    CV_CHECK_EQ(b.ws->version_count(), std::size_t{2});
}

CV_TEST_MAIN()
