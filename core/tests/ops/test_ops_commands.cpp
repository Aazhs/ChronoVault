#include "chronovault/ops/command.h"
#include "chronovault/sha256.h"
#include "test_harness.h"

using namespace chronovault;

namespace {
struct Env {
    MemoryWorkspaceFs fs;
    MemoryContentStore store;
    void put(const std::string& p, const std::string& c) { CV_CHECK(fs.write(p, to_bytes(c)).ok()); }
    std::string get(const std::string& p) {
        auto r = fs.read(p);
        return r.ok() ? to_string(*r) : std::string("<missing>");
    }
};
} // namespace

CV_TEST(create_apply_revert) {
    Env e;
    auto c = make_create_command(e.fs, e.store, "a.txt", to_bytes("hello"));
    CV_CHECK(c->apply().ok());
    CV_CHECK_EQ(e.get("a.txt"), std::string("hello"));
    CV_CHECK(!c->before_hash());
    CV_CHECK_EQ(*c->after_hash(), content_hash(std::string_view("hello")));
    CV_CHECK(c->revert().ok());
    CV_CHECK(!e.fs.exists("a.txt"));
}

CV_TEST(create_fails_when_exists) {
    Env e;
    e.put("a.txt", "x");
    auto c = make_create_command(e.fs, e.store, "a.txt", to_bytes("y"));
    CV_CHECK(c->apply().code() == ErrorCode::already_exists);
    CV_CHECK_EQ(e.get("a.txt"), std::string("x"));
    CV_CHECK(!c->applied());
}

CV_TEST(edit_apply_revert) {
    Env e;
    e.put("a.txt", "old");
    auto c = make_edit_command(e.fs, e.store, "a.txt", to_bytes("new"));
    CV_CHECK(c->apply().ok());
    CV_CHECK_EQ(e.get("a.txt"), std::string("new"));
    CV_CHECK_EQ(*c->before_hash(), content_hash(std::string_view("old")));
    CV_CHECK(e.store.contains(*c->before_hash()));
    CV_CHECK(c->revert().ok());
    CV_CHECK_EQ(e.get("a.txt"), std::string("old"));
}

CV_TEST(edit_requires_existence) {
    Env e;
    auto c = make_edit_command(e.fs, e.store, "nope.txt", to_bytes("x"));
    CV_CHECK(c->apply().code() == ErrorCode::not_found);
}

CV_TEST(rename_and_move_roundtrip) {
    Env e;
    e.put("a.txt", "data");
    for (auto kind : {OperationKind::rename, OperationKind::move}) {
        auto c = make_rename_command(e.fs, e.store, kind, "a.txt", "dir/b.txt");
        CV_CHECK(c->kind() == kind);
        CV_CHECK(c->apply().ok());
        CV_CHECK(!e.fs.exists("a.txt"));
        CV_CHECK_EQ(e.get("dir/b.txt"), std::string("data"));
        CV_CHECK_EQ(*c->before_hash(), *c->after_hash());
        CV_CHECK(c->revert().ok());
        CV_CHECK_EQ(e.get("a.txt"), std::string("data"));
        CV_CHECK(!e.fs.exists("dir/b.txt"));
    }
}

CV_TEST(rename_preconditions) {
    Env e;
    e.put("a.txt", "1");
    e.put("b.txt", "2");
    CV_CHECK(make_rename_command(e.fs, e.store, OperationKind::rename, "a.txt", "b.txt")->apply().code() ==
             ErrorCode::already_exists);
    CV_CHECK(make_rename_command(e.fs, e.store, OperationKind::rename, "zz.txt", "c.txt")->apply().code() ==
             ErrorCode::not_found);
    CV_CHECK(make_rename_command(e.fs, e.store, OperationKind::rename, "a.txt", "a.txt")->apply().code() ==
             ErrorCode::invalid_argument);
    CV_CHECK_EQ(e.get("a.txt"), std::string("1"));
    CV_CHECK_EQ(e.get("b.txt"), std::string("2"));
}

CV_TEST(delete_apply_revert) {
    Env e;
    e.put("a.txt", "keep me");
    auto c = make_delete_command(e.fs, e.store, "a.txt");
    CV_CHECK(c->apply().ok());
    CV_CHECK(!e.fs.exists("a.txt"));
    CV_CHECK(!c->after_hash());
    CV_CHECK(e.store.contains(*c->before_hash()));
    CV_CHECK(c->revert().ok());
    CV_CHECK_EQ(e.get("a.txt"), std::string("keep me"));
}

CV_TEST(delete_requires_existence) {
    Env e;
    CV_CHECK(make_delete_command(e.fs, e.store, "x")->apply().code() == ErrorCode::not_found);
}

CV_TEST(restore_overwrites_and_reverts) {
    Env e;
    auto h = e.store.put(to_bytes("v1"));
    CV_REQUIRE(h.ok());
    e.put("a.txt", "v2");
    auto c = make_restore_command(e.fs, e.store, "a.txt", *h);
    CV_CHECK(c->apply().ok());
    CV_CHECK_EQ(e.get("a.txt"), std::string("v1"));
    CV_CHECK(c->revert().ok());
    CV_CHECK_EQ(e.get("a.txt"), std::string("v2"));
}

CV_TEST(restore_of_missing_file_reverts_to_absent) {
    Env e;
    auto h = e.store.put(to_bytes("v1"));
    auto c = make_restore_command(e.fs, e.store, "gone.txt", *h);
    CV_CHECK(c->apply().ok());
    CV_CHECK(!c->before_hash());
    CV_CHECK_EQ(e.get("gone.txt"), std::string("v1"));
    CV_CHECK(c->revert().ok());
    CV_CHECK(!e.fs.exists("gone.txt"));
}

CV_TEST(restore_unknown_blob_fails) {
    Env e;
    auto c = make_restore_command(e.fs, e.store, "a.txt", content_hash(std::string_view("never stored")));
    CV_CHECK(!c->apply().ok());
    CV_CHECK(!e.fs.exists("a.txt"));
}

CV_TEST(path_traversal_rejected) {
    Env e;
    CV_CHECK(make_create_command(e.fs, e.store, "../evil", to_bytes("x"))->apply().code() ==
             ErrorCode::path_outside_workspace);
    CV_CHECK(make_create_command(e.fs, e.store, "/abs", to_bytes("x"))->apply().code() ==
             ErrorCode::path_outside_workspace);
    e.put("a", "1");
    CV_CHECK(!make_rename_command(e.fs, e.store, OperationKind::move, "a", "../x")->apply().ok());
    CV_CHECK(e.fs.exists("a"));
}

CV_TEST(state_machine_misuse) {
    Env e;
    auto c = make_create_command(e.fs, e.store, "a", to_bytes("x"));
    CV_CHECK(c->revert().code() == ErrorCode::invalid_state);
    CV_CHECK(c->apply().ok());
    CV_CHECK(c->apply().code() == ErrorCode::invalid_state);
    CV_CHECK(c->revert().ok());
    CV_CHECK(c->apply().ok());  // reapplying after revert is allowed
}

CV_TEST_MAIN()
