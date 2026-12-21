#include "chronovault/ops/engine.h"
#include "chronovault/sha256.h"
#include "chronovault/uuid.h"
#include "test_harness.h"

#include <map>
#include <thread>

using namespace chronovault;

namespace {

OperationRequest make_req(OperationKind k, std::string path, std::optional<std::string> content = std::nullopt,
                          std::optional<std::string> new_path = std::nullopt) {
    OperationRequest r;
    r.kind = k;
    r.path = std::move(path);
    if (content) r.content_base64 = base64_encode(*content);
    r.new_path = std::move(new_path);
    return r;
}
OperationRequest create_req(const std::string& p, const std::string& c) { return make_req(OperationKind::create, p, c); }
OperationRequest edit_req(const std::string& p, const std::string& c) { return make_req(OperationKind::edit, p, c); }
OperationRequest rename_req(const std::string& p, const std::string& n) {
    return make_req(OperationKind::rename, p, std::nullopt, n);
}
OperationRequest delete_req(const std::string& p) { return make_req(OperationKind::del, p); }

struct Fx {
    MemoryWorkspaceFs fs;
    MemoryContentStore store;
    std::string ws = new_id();
    std::string dev = new_id();
    std::string get(const std::string& p) {
        auto r = fs.read(p);
        return r.ok() ? to_string(*r) : std::string("<missing>");
    }
    std::map<std::string, std::string> snapshot() {
        std::map<std::string, std::string> m;
        auto files = fs.list_files();
        for (auto& e : *files) m[e.path] = get(e.path);
        return m;
    }
};

using Snap = std::map<std::string, std::string>;

} // namespace

CV_TEST(execute_fills_operation_record) {
    Fx f;
    OperationEngine eng(f.fs, f.store, f.ws, f.dev);
    auto op = eng.execute(create_req("docs/a.txt", "hello"));
    CV_REQUIRE(op.ok());
    CV_CHECK(Uuid::is_valid(op->id));
    CV_CHECK(Uuid::is_valid(op->version_id));
    CV_CHECK_EQ(op->workspace_id, f.ws);
    CV_CHECK_EQ(op->device_id, f.dev);
    CV_CHECK(op->kind == OperationKind::create);
    CV_CHECK(!op->before_hash);
    CV_CHECK_EQ(*op->after_hash, content_hash(std::string_view("hello")));
    CV_CHECK(!op->parent_version_id);
    CV_CHECK(!op->reverts_operation_id);
    CV_CHECK_EQ(op->lamport, std::uint64_t{1});
    CV_CHECK_EQ(op->idempotency_key, f.dev + ":1");
    CV_CHECK_EQ(op->created_at.size(), std::size_t{24});
    CV_CHECK_EQ(f.get("docs/a.txt"), std::string("hello"));
    // The record must survive the JSON round trip of the shared contract.
    auto back = operation_from_json(to_json(*op));
    CV_REQUIRE(back.ok());
    CV_CHECK(*back == *op);
}

CV_TEST(execute_edit_hashes) {
    Fx f;
    OperationEngine eng(f.fs, f.store, f.ws, f.dev);
    CV_REQUIRE(eng.execute(create_req("a", "one")).ok());
    auto op = eng.execute(edit_req("a", "two"));
    CV_REQUIRE(op.ok());
    CV_CHECK_EQ(*op->before_hash, content_hash(std::string_view("one")));
    CV_CHECK_EQ(*op->after_hash, content_hash(std::string_view("two")));
}

CV_TEST(execute_rename_move_delete_hashes) {
    Fx f;
    OperationEngine eng(f.fs, f.store, f.ws, f.dev);
    CV_REQUIRE(eng.execute(create_req("a", "x")).ok());
    auto h = content_hash(std::string_view("x"));
    auto r = eng.execute(rename_req("a", "b"));
    CV_REQUIRE(r.ok());
    CV_CHECK_EQ(*r->new_path, std::string("b"));
    CV_CHECK_EQ(*r->before_hash, h);
    CV_CHECK_EQ(*r->after_hash, h);
    auto m = eng.execute(make_req(OperationKind::move, "b", std::nullopt, "dir/c"));
    CV_REQUIRE(m.ok());
    CV_CHECK(m->kind == OperationKind::move);
    auto d = eng.execute(delete_req("dir/c"));
    CV_REQUIRE(d.ok());
    CV_CHECK(d->after_hash == std::nullopt);
    CV_CHECK_EQ(*d->before_hash, h);
    CV_CHECK(f.snapshot().empty());
}

CV_TEST(precondition_failures_leave_state_untouched) {
    Fx f;
    OperationEngine eng(f.fs, f.store, f.ws, f.dev);
    CV_REQUIRE(eng.execute(create_req("a", "1")).ok());
    CV_REQUIRE(eng.execute(create_req("b", "2")).ok());
    CV_CHECK(eng.execute(create_req("a", "dup")).code() == ErrorCode::already_exists);
    CV_CHECK(eng.execute(edit_req("zzz", "x")).code() == ErrorCode::not_found);
    CV_CHECK(eng.execute(delete_req("zzz")).code() == ErrorCode::not_found);
    CV_CHECK(eng.execute(rename_req("zzz", "q")).code() == ErrorCode::not_found);
    CV_CHECK(eng.execute(rename_req("a", "b")).code() == ErrorCode::already_exists);
    CV_CHECK(eng.execute(make_req(OperationKind::create, "nocontent")).code() == ErrorCode::invalid_argument);
    CV_CHECK(eng.execute(make_req(OperationKind::rename, "a")).code() == ErrorCode::invalid_argument);
    OperationRequest bad64 = create_req("c", "x");
    bad64.content_base64 = "!!!not base64!!!";
    CV_CHECK(!eng.execute(bad64).ok());
    CV_CHECK_EQ(eng.undo_size(), std::size_t{2});
    Snap expect;
    expect["a"] = "1";
    expect["b"] = "2";
    CV_CHECK(f.snapshot() == expect);
}

CV_TEST(path_traversal_rejected) {
    Fx f;
    OperationEngine eng(f.fs, f.store, f.ws, f.dev);
    CV_CHECK(eng.execute(create_req("../escape", "x")).code() == ErrorCode::path_outside_workspace);
    CV_CHECK(eng.execute(create_req("/etc/passwd", "x")).code() == ErrorCode::path_outside_workspace);
    CV_CHECK(eng.execute(create_req("a/../../b", "x")).code() == ErrorCode::path_outside_workspace);
    CV_REQUIRE(eng.execute(create_req("ok", "x")).ok());
    CV_CHECK(!eng.execute(rename_req("ok", "../out")).ok());
    CV_CHECK(!eng.can_redo());
    CV_CHECK_EQ(eng.undo_size(), std::size_t{1});
}

CV_TEST(paths_are_normalized_in_the_record) {
    Fx f;
    OperationEngine eng(f.fs, f.store, f.ws, f.dev);
    auto op = eng.execute(create_req("a//b/c.txt", "x"));
    CV_REQUIRE(op.ok());
    CV_CHECK_EQ(op->path, std::string("a/b/c.txt"));
}

CV_TEST(undo_redo_basic_create) {
    Fx f;
    OperationEngine eng(f.fs, f.store, f.ws, f.dev);
    auto c = eng.execute(create_req("a", "x"));
    CV_REQUIRE(c.ok());
    auto u = eng.undo();
    CV_REQUIRE(u.ok());
    CV_CHECK(u->kind == OperationKind::del);  // inverse is a concrete delete
    CV_CHECK_EQ(*u->reverts_operation_id, c->id);
    CV_CHECK(u->id != c->id);
    CV_CHECK(!f.fs.exists("a"));
    CV_CHECK(eng.can_redo());
    CV_CHECK(!eng.can_undo());
    auto r = eng.redo();
    CV_REQUIRE(r.ok());
    CV_CHECK(r->kind == OperationKind::create);
    CV_CHECK_EQ(*r->reverts_operation_id, u->id);
    CV_CHECK_EQ(f.get("a"), std::string("x"));
    CV_CHECK(eng.can_undo());
    CV_CHECK(!eng.can_redo());
}

CV_TEST(undo_redo_empty_is_stack_underflow) {
    Fx f;
    OperationEngine eng(f.fs, f.store, f.ws, f.dev);
    CV_CHECK(eng.undo().code() == ErrorCode::stack_underflow);
    CV_CHECK(eng.redo().code() == ErrorCode::stack_underflow);
    CV_REQUIRE(eng.execute(create_req("a", "x")).ok());
    CV_REQUIRE(eng.undo().ok());
    CV_CHECK(eng.undo().code() == ErrorCode::stack_underflow);
    CV_REQUIRE(eng.redo().ok());
    CV_CHECK(eng.redo().code() == ErrorCode::stack_underflow);
}

CV_TEST(undo_each_kind_restores_exact_state) {
    Fx f;
    OperationEngine eng(f.fs, f.store, f.ws, f.dev);
    CV_REQUIRE(eng.execute(create_req("a.txt", "v1")).ok());
    Snap s1 = f.snapshot();
    CV_REQUIRE(eng.execute(edit_req("a.txt", "v2")).ok());
    Snap s2 = f.snapshot();
    CV_REQUIRE(eng.execute(rename_req("a.txt", "b.txt")).ok());
    Snap s3 = f.snapshot();
    CV_REQUIRE(eng.execute(make_req(OperationKind::move, "b.txt", std::nullopt, "d/c.txt")).ok());
    Snap s4 = f.snapshot();
    CV_REQUIRE(eng.execute(delete_req("d/c.txt")).ok());
    Snap s5 = f.snapshot();
    CV_CHECK(s5.empty());

    CV_REQUIRE(eng.undo().ok());
    CV_CHECK(f.snapshot() == s4);
    CV_REQUIRE(eng.undo().ok());
    CV_CHECK(f.snapshot() == s3);
    CV_REQUIRE(eng.undo().ok());
    CV_CHECK(f.snapshot() == s2);
    CV_REQUIRE(eng.undo().ok());
    CV_CHECK(f.snapshot() == s1);
    CV_REQUIRE(eng.undo().ok());
    CV_CHECK(f.snapshot().empty());

    CV_REQUIRE(eng.redo().ok());
    CV_CHECK(f.snapshot() == s1);
    CV_REQUIRE(eng.redo().ok());
    CV_CHECK(f.snapshot() == s2);
    CV_REQUIRE(eng.redo().ok());
    CV_CHECK(f.snapshot() == s3);
    CV_REQUIRE(eng.redo().ok());
    CV_CHECK(f.snapshot() == s4);
    CV_REQUIRE(eng.redo().ok());
    CV_CHECK(f.snapshot() == s5);
    CV_CHECK(!eng.can_redo());
}

CV_TEST(multiple_undos_then_redos_restore_exact_hashes) {
    Fx f;
    OperationEngine eng(f.fs, f.store, f.ws, f.dev);
    CV_REQUIRE(eng.execute(create_req("f", "A")).ok());
    auto e1 = eng.execute(edit_req("f", "B"));
    auto e2 = eng.execute(edit_req("f", "C"));
    CV_REQUIRE(e1.ok() && e2.ok());
    auto u1 = eng.undo();
    auto u2 = eng.undo();
    CV_REQUIRE(u1.ok() && u2.ok());
    CV_CHECK_EQ(f.get("f"), std::string("A"));
    CV_CHECK_EQ(*u1->before_hash, *e2->after_hash);
    CV_CHECK_EQ(*u1->after_hash, *e2->before_hash);
    CV_CHECK_EQ(*u2->after_hash, *e1->before_hash);
    auto r1 = eng.redo();
    CV_REQUIRE(r1.ok());
    CV_CHECK_EQ(f.get("f"), std::string("B"));
    CV_CHECK_EQ(*r1->after_hash, *e1->after_hash);
    CV_CHECK_EQ(*r1->reverts_operation_id, u2->id);
    auto r2 = eng.redo();
    CV_REQUIRE(r2.ok());
    CV_CHECK_EQ(f.get("f"), std::string("C"));
    CV_CHECK_EQ(*r2->after_hash, *e2->after_hash);
    CV_CHECK_EQ(*r2->reverts_operation_id, u1->id);
    // Undo again after redo still works.
    CV_REQUIRE(eng.undo().ok());
    CV_CHECK_EQ(f.get("f"), std::string("B"));
}

CV_TEST(new_execute_clears_redo) {
    Fx f;
    OperationEngine eng(f.fs, f.store, f.ws, f.dev);
    CV_REQUIRE(eng.execute(create_req("a", "1")).ok());
    CV_REQUIRE(eng.execute(edit_req("a", "2")).ok());
    CV_REQUIRE(eng.undo().ok());
    CV_CHECK(eng.can_redo());
    CV_REQUIRE(eng.execute(edit_req("a", "3")).ok());
    CV_CHECK(!eng.can_redo());
    CV_CHECK(eng.redo().code() == ErrorCode::stack_underflow);
    CV_CHECK_EQ(f.get("a"), std::string("3"));
}

CV_TEST(failed_execute_does_not_clear_redo) {
    Fx f;
    OperationEngine eng(f.fs, f.store, f.ws, f.dev);
    CV_REQUIRE(eng.execute(create_req("a", "1")).ok());
    CV_REQUIRE(eng.undo().ok());
    CV_CHECK(!eng.execute(edit_req("missing", "x")).ok());
    CV_CHECK(eng.can_redo());
}

CV_TEST(undo_failure_keeps_stacks_intact) {
    Fx f;
    OperationEngine eng(f.fs, f.store, f.ws, f.dev);
    CV_REQUIRE(eng.execute(create_req("a", "1")).ok());
    CV_REQUIRE(eng.execute(delete_req("a")).ok());
    // Someone recreates the file outside the engine; undoing the delete must not clobber it.
    CV_REQUIRE(f.fs.write("a", to_bytes("external")).ok());
    CV_CHECK(eng.undo().code() == ErrorCode::conflict);
    CV_CHECK_EQ(f.get("a"), std::string("external"));
    CV_CHECK_EQ(eng.undo_size(), std::size_t{2});
    CV_CHECK_EQ(eng.redo_size(), std::size_t{0});
}

CV_TEST(undo_edit_refuses_to_clobber_newer_content) {
    Fx f;
    OperationEngine eng(f.fs, f.store, f.ws, f.dev);
    CV_REQUIRE(eng.execute(create_req("a", "1")).ok());
    CV_REQUIRE(eng.execute(edit_req("a", "2")).ok());
    // A newer change arrives outside the engine (sync, external editor).
    CV_REQUIRE(f.fs.write("a", to_bytes("3")).ok());
    CV_CHECK(eng.undo().code() == ErrorCode::conflict);
    CV_CHECK_EQ(f.get("a"), std::string("3"));
    CV_CHECK_EQ(eng.undo_size(), std::size_t{2});
    // Putting the file back makes undo legal again.
    CV_REQUIRE(f.fs.write("a", to_bytes("2")).ok());
    CV_REQUIRE(eng.undo().ok());
    CV_CHECK_EQ(f.get("a"), std::string("1"));
}

CV_TEST(redo_refuses_when_workspace_moved_on) {
    Fx f;
    OperationEngine eng(f.fs, f.store, f.ws, f.dev);
    CV_REQUIRE(eng.execute(create_req("a", "1")).ok());
    CV_REQUIRE(eng.execute(rename_req("a", "b")).ok());
    CV_REQUIRE(eng.undo().ok());  // back at "a"
    CV_REQUIRE(f.fs.write("b", to_bytes("someone else")).ok());
    CV_CHECK(eng.redo().code() == ErrorCode::conflict);
    CV_CHECK_EQ(f.get("b"), std::string("someone else"));
    CV_CHECK_EQ(eng.redo_size(), std::size_t{1});
}

CV_TEST(clear_stacks_keeps_workspace) {
    Fx f;
    OperationEngine eng(f.fs, f.store, f.ws, f.dev);
    CV_REQUIRE(eng.execute(create_req("a", "1")).ok());
    CV_REQUIRE(eng.execute(edit_req("a", "2")).ok());
    CV_REQUIRE(eng.undo().ok());
    eng.clear_stacks();
    CV_CHECK(!eng.can_undo());
    CV_CHECK(!eng.can_redo());
    CV_CHECK(eng.undo().code() == ErrorCode::stack_underflow);
    CV_CHECK_EQ(f.get("a"), std::string("1"));
}

CV_TEST(lamport_monotonic_and_idempotency_keys) {
    Fx f;
    OperationEngine eng(f.fs, f.store, f.ws, f.dev);
    std::uint64_t last = 0;
    std::map<std::string, int> keys;
    auto check = [&](const Result<Operation>& op) {
        CV_REQUIRE(op.ok());
        CV_CHECK(op->lamport > last);
        last = op->lamport;
        CV_CHECK_EQ(op->idempotency_key, f.dev + ":" + std::to_string(op->lamport));
        ++keys[op->idempotency_key];
    };
    check(eng.execute(create_req("a", "1")));
    check(eng.execute(edit_req("a", "2")));
    check(eng.undo());
    check(eng.redo());
    check(eng.undo());
    CV_CHECK_EQ(keys.size(), std::size_t{5});
    CV_CHECK_EQ(last, std::uint64_t{5});
}

CV_TEST(hooks_supply_head_lamport_and_receive_ops) {
    Fx f;
    std::vector<Operation> seen;
    std::uint64_t lam = 100;
    std::string head = new_id();
    HistoryHooks h;
    h.head_version = [&] { return std::optional<std::string>(head); };
    h.next_lamport = [&] { return ++lam; };
    h.on_applied = [&](const Operation& op) {
        seen.push_back(op);
        head = op.version_id;
        return Status{};
    };
    OperationEngine eng(f.fs, f.store, f.ws, f.dev, h);
    auto a = eng.execute(create_req("a", "1"));
    auto b = eng.execute(edit_req("a", "2"));
    auto u = eng.undo();
    CV_REQUIRE(a.ok() && b.ok() && u.ok());
    CV_CHECK_EQ(a->lamport, std::uint64_t{101});
    CV_CHECK_EQ(u->lamport, std::uint64_t{103});
    CV_CHECK_EQ(*b->parent_version_id, a->version_id);
    CV_CHECK_EQ(*u->parent_version_id, b->version_id);
    CV_CHECK_EQ(seen.size(), std::size_t{3});
    CV_CHECK(seen[2] == *u);
    CV_CHECK_EQ(u->idempotency_key, f.dev + ":103");
}

CV_TEST(on_applied_failure_rolls_back_every_kind) {
    Fx f;
    bool fail = false;
    HistoryHooks h;
    h.on_applied = [&](const Operation&) {
        return fail ? Status(ErrorCode::io_error, "disk full") : Status{};
    };
    OperationEngine eng(f.fs, f.store, f.ws, f.dev, h);
    CV_REQUIRE(eng.execute(create_req("a", "1")).ok());
    Snap before = f.snapshot();
    fail = true;
    CV_CHECK(eng.execute(create_req("n", "x")).code() == ErrorCode::io_error);
    CV_CHECK(eng.execute(edit_req("a", "2")).code() == ErrorCode::io_error);
    CV_CHECK(eng.execute(rename_req("a", "z")).code() == ErrorCode::io_error);
    CV_CHECK(eng.execute(delete_req("a")).code() == ErrorCode::io_error);
    CV_CHECK(f.snapshot() == before);
    CV_CHECK_EQ(eng.undo_size(), std::size_t{1});
    // Undo failure also rolls back and keeps stacks.
    CV_CHECK(eng.undo().code() == ErrorCode::io_error);
    CV_CHECK(f.snapshot() == before);
    CV_CHECK_EQ(eng.undo_size(), std::size_t{1});
    CV_CHECK_EQ(eng.redo_size(), std::size_t{0});
    fail = false;
    CV_REQUIRE(eng.undo().ok());
    fail = true;
    CV_CHECK(eng.redo().code() == ErrorCode::io_error);
    CV_CHECK(!f.fs.exists("a"));
    CV_CHECK_EQ(eng.redo_size(), std::size_t{1});
}

CV_TEST(restore_uses_content_hash_at) {
    Fx f;
    std::string version = new_id();
    std::optional<std::string> answer;
    HistoryHooks h;
    h.content_hash_at = [&](const std::string& v, const std::string& p) -> Result<std::optional<std::string>> {
        CV_CHECK_EQ(v, version);
        CV_CHECK_EQ(p, std::string("a"));
        return answer;
    };
    OperationEngine eng(f.fs, f.store, f.ws, f.dev, h);
    auto c = eng.execute(create_req("a", "old"));
    CV_REQUIRE(c.ok());
    answer = *c->after_hash;
    CV_REQUIRE(eng.execute(edit_req("a", "new")).ok());

    OperationRequest rr;
    rr.kind = OperationKind::restore;
    rr.path = "a";
    rr.restore_from_version_id = version;
    auto r = eng.execute(rr);
    CV_REQUIRE(r.ok());
    CV_CHECK_EQ(f.get("a"), std::string("old"));
    CV_CHECK_EQ(*r->restore_from_version_id, version);
    CV_CHECK_EQ(*r->after_hash, *c->after_hash);
    CV_CHECK_EQ(*r->before_hash, content_hash(std::string_view("new")));

    CV_REQUIRE(eng.undo().ok());
    CV_CHECK_EQ(f.get("a"), std::string("new"));
    auto re = eng.redo();
    CV_REQUIRE(re.ok());
    CV_CHECK(re->kind == OperationKind::restore);
    CV_CHECK_EQ(f.get("a"), std::string("old"));

    // File absent at that version -> not_found; hook error propagates.
    answer.reset();
    CV_CHECK(eng.execute(rr).code() == ErrorCode::not_found);
}

CV_TEST(restore_deleted_file_and_undo_deletes_again) {
    Fx f;
    std::string version = new_id();
    std::string hash;
    HistoryHooks h;
    h.content_hash_at = [&](const std::string&, const std::string&) -> Result<std::optional<std::string>> {
        return std::optional<std::string>(hash);
    };
    OperationEngine eng(f.fs, f.store, f.ws, f.dev, h);
    auto c = eng.execute(create_req("a", "precious"));
    hash = *c->after_hash;
    CV_REQUIRE(eng.execute(delete_req("a")).ok());
    OperationRequest rr;
    rr.kind = OperationKind::restore;
    rr.path = "a";
    rr.restore_from_version_id = version;
    CV_REQUIRE(eng.execute(rr).ok());
    CV_CHECK_EQ(f.get("a"), std::string("precious"));
    CV_REQUIRE(eng.undo().ok());
    CV_CHECK(!f.fs.exists("a"));
}

CV_TEST(restore_default_hook_is_unsupported_and_validates_args) {
    Fx f;
    OperationEngine eng(f.fs, f.store, f.ws, f.dev);
    OperationRequest rr;
    rr.kind = OperationKind::restore;
    rr.path = "a";
    CV_CHECK(eng.execute(rr).code() == ErrorCode::invalid_argument);
    rr.restore_from_version_id = "not-a-uuid";
    CV_CHECK(eng.execute(rr).code() == ErrorCode::invalid_argument);
    rr.restore_from_version_id = new_id();
    CV_CHECK(eng.execute(rr).code() == ErrorCode::unsupported);
}

CV_TEST(stack_state_top_first_and_json) {
    Fx f;
    OperationEngine eng(f.fs, f.store, f.ws, f.dev);
    auto a = eng.execute(create_req("a", "1"));
    auto b = eng.execute(rename_req("a", "b"));
    auto c = eng.execute(edit_req("b", "2"));
    CV_REQUIRE(a.ok() && b.ok() && c.ok());
    CV_REQUIRE(eng.undo().ok());
    StackState s = eng.stack_state();
    CV_REQUIRE(s.undo.size() == 2);
    CV_REQUIRE(s.redo.size() == 1);
    CV_CHECK_EQ(s.undo[0].id, b->id);
    CV_CHECK_EQ(s.undo[1].id, a->id);
    CV_CHECK_EQ(s.redo[0].id, c->id);
    CV_CHECK(s.can_undo && s.can_redo);
    Json j = to_json(s);
    CV_CHECK(j["can_undo"].get<bool>());
    CV_CHECK_EQ(j["undo"][0]["kind"].get<std::string>(), std::string("rename"));
    CV_CHECK_EQ(j["undo"][0]["new_path"].get<std::string>(), std::string("b"));
    CV_CHECK(!j["undo"][1].contains("new_path"));
    CV_CHECK_EQ(j["redo"][0]["id"].get<std::string>(), c->id);
    CV_CHECK(j["undo"][0]["created_at"].is_string());
}

CV_TEST(stack_capacity_option_bounds_history) {
    Fx f;
    EngineOptions opt;
    opt.stack_capacity = 2;
    OperationEngine eng(f.fs, f.store, f.ws, f.dev, {}, opt);
    CV_REQUIRE(eng.execute(create_req("a", "0")).ok());
    for (int i = 1; i <= 4; ++i) CV_REQUIRE(eng.execute(edit_req("a", std::to_string(i))).ok());
    CV_CHECK_EQ(eng.undo_size(), std::size_t{2});
    CV_REQUIRE(eng.undo().ok());
    CV_REQUIRE(eng.undo().ok());
    CV_CHECK_EQ(f.get("a"), std::string("2"));
    CV_CHECK(eng.undo().code() == ErrorCode::stack_underflow);
}

CV_TEST(serialize_roundtrip_survives_restart) {
    Fx f;
    OperationEngine eng(f.fs, f.store, f.ws, f.dev);
    CV_REQUIRE(eng.execute(create_req("a", "1")).ok());
    CV_REQUIRE(eng.execute(edit_req("a", "2")).ok());
    CV_REQUIRE(eng.execute(rename_req("a", "b")).ok());
    CV_REQUIRE(eng.undo().ok());
    Json saved = eng.serialize_stacks();
    // Go through text to prove it is plain JSON.
    auto parsed = parse_json(saved.dump());
    CV_REQUIRE(parsed.ok());

    OperationEngine eng2(f.fs, f.store, f.ws, f.dev);
    CV_REQUIRE(eng2.load_stacks(*parsed).ok());
    CV_CHECK(to_json(eng2.stack_state()) == to_json(eng.stack_state()));
    CV_CHECK(eng2.serialize_stacks() == saved);
    // New engine continues lamport above anything seen.
    auto op = eng2.redo();
    CV_REQUIRE(op.ok());
    CV_CHECK(op->lamport > 4);
    CV_CHECK_EQ(f.get("b"), std::string("2"));
    CV_REQUIRE(eng2.undo().ok());
    CV_REQUIRE(eng2.undo().ok());
    CV_CHECK_EQ(f.get("a"), std::string("1"));
    CV_REQUIRE(eng2.undo().ok());
    CV_CHECK(f.snapshot().empty());
}

CV_TEST(serialize_empty_roundtrip) {
    Fx f;
    OperationEngine eng(f.fs, f.store, f.ws, f.dev);
    OperationEngine eng2(f.fs, f.store, f.ws, f.dev);
    CV_REQUIRE(eng2.load_stacks(eng.serialize_stacks()).ok());
    CV_CHECK(!eng2.can_undo() && !eng2.can_redo());
}

CV_TEST(load_rejects_malformed_input_and_keeps_state) {
    Fx f;
    OperationEngine eng(f.fs, f.store, f.ws, f.dev);
    CV_REQUIRE(eng.execute(create_req("a", "1")).ok());
    Json good = eng.serialize_stacks();

    auto expect_bad = [&](Json j) {
        auto st = eng.load_stacks(j);
        CV_CHECK(st.code() == ErrorCode::serialization_error);
        CV_CHECK_EQ(eng.undo_size(), std::size_t{1});
    };
    expect_bad(Json(42));
    expect_bad(Json::array());
    expect_bad(Json::object());
    { Json j = good; j["version"] = 2; expect_bad(j); }
    { Json j = good; j.erase("undo"); expect_bad(j); }
    { Json j = good; j["undo"] = "nope"; expect_bad(j); }
    { Json j = good; j["undo"][0].erase("operation"); expect_bad(j); }
    { Json j = good; j["undo"][0]["operation"].erase("id"); expect_bad(j); }
    { Json j = good; j["undo"][0]["operation"]["path"] = "../x"; expect_bad(j); }
    { Json j = good; j["undo"][0]["operation"].erase("after_hash"); expect_bad(j); }
    { Json j = good; j["undo"][0]["operation"]["after_hash"] = "sha256:zz"; expect_bad(j); }
    { Json j = good; j["redo"] = Json::array({Json::object()}); expect_bad(j); }
    { Json j = good; j["redo"] = good["undo"]; j["redo"][0]["inverse_operation_id"] = "bogus"; expect_bad(j); }
    { Json j = good; j["lamport"] = "x"; expect_bad(j); }
    // Still functional afterwards.
    CV_REQUIRE(eng.undo().ok());
}

CV_TEST(concurrent_execute_is_serialized) {
    Fx f;
    OperationEngine eng(f.fs, f.store, f.ws, f.dev);
    constexpr int kThreads = 4;
    constexpr int kEach = 50;
    std::vector<std::thread> ts;
    for (int t = 0; t < kThreads; ++t) {
        ts.emplace_back([&, t] {
            for (int i = 0; i < kEach; ++i) {
                auto r = eng.execute(create_req("t" + std::to_string(t) + "/f" + std::to_string(i), "x"));
                CV_CHECK(r.ok());
            }
        });
    }
    for (auto& t : ts) t.join();
    CV_CHECK_EQ(eng.undo_size(), std::size_t{kThreads * kEach});
    auto st = eng.stack_state();
    std::uint64_t lam_sum = 0;
    for (auto& e : st.undo) lam_sum += 1, (void)e;
    CV_CHECK_EQ(lam_sum, std::uint64_t{kThreads * kEach});
    CV_CHECK_EQ(eng.serialize_stacks()["lamport"].get<int>(), kThreads * kEach);
}

CV_TEST_MAIN()
