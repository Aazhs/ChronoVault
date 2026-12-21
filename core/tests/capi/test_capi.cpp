// C ABI (CV-06): exercised through the shared library exactly as Dart FFI
// will use it: C strings in, JSON strings out, every result freed.
#include "chronovault/chronovault_c.h"
#include "test_harness.h"

#include <nlohmann/json.hpp>

#include <array>
#include <atomic>
#include <chrono>
#include <filesystem>
#include <fstream>
#include <string>
#include <thread>
#include <vector>

namespace fs = std::filesystem;
using Json = nlohmann::json;

namespace {

struct TempDir {
    fs::path path;
    TempDir() {
        static std::atomic<int> n{0};
        auto t = std::chrono::steady_clock::now().time_since_epoch().count();
        path = fs::temp_directory_path() / ("cv-capi-test-" + std::to_string(t) + "-" + std::to_string(n++));
        fs::create_directories(path / "work");
    }
    ~TempDir() {
        std::error_code ec;
        fs::remove_all(path, ec);
    }
    std::string root() const { return (path / "work").string(); }
    std::string state() const { return (path / "state").string(); }
};

const char* kDevA = "aaaaaaaa-0000-4000-8000-000000000001";
const char* kDevB = "bbbbbbbb-0000-4000-8000-000000000002";
const char* kWs = "11111111-2222-4333-8444-555555555555";

/// Takes ownership of a returned string, parses it, frees it.
Json take(char* s) {
    if (!s) return Json();
    Json j = Json::parse(s);
    cv_string_free(s);
    return j;
}

struct Call {
    cv_status status;
    Json json;
};

template <typename F>
Call call(F&& f) {
    char* out = nullptr;
    cv_status st = f(&out);
    return Call{st, take(out)};
}

std::string b64(const std::string& in) {
    static const char* t = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";
    std::string out;
    std::size_t i = 0;
    for (; i + 2 < in.size(); i += 3) {
        unsigned v = (unsigned char)in[i] << 16 | (unsigned char)in[i + 1] << 8 | (unsigned char)in[i + 2];
        out += {t[v >> 18], t[(v >> 12) & 63], t[(v >> 6) & 63], t[v & 63]};
    }
    if (i + 1 == in.size()) {
        unsigned v = (unsigned char)in[i] << 16;
        out += {t[v >> 18], t[(v >> 12) & 63], '=', '='};
    } else if (i + 2 == in.size()) {
        unsigned v = (unsigned char)in[i] << 16 | (unsigned char)in[i + 1] << 8;
        out += {t[v >> 18], t[(v >> 12) & 63], t[(v >> 6) & 63], '='};
    }
    return out;
}

Call exec(cv_engine* e, const Json& req) {
    std::string s = req.dump();
    return call([&](char** o) { return cv_execute(e, s.c_str(), o); });
}

Json create(const std::string& path, const std::string& content) {
    return Json{{"kind", "create"}, {"path", path}, {"content_base64", b64(content)}};
}
Json edit(const std::string& path, const std::string& content) {
    return Json{{"kind", "edit"}, {"path", path}, {"content_base64", b64(content)}};
}

std::string slurp(const fs::path& p) {
    std::ifstream in(p, std::ios::binary);
    return std::string(std::istreambuf_iterator<char>(in), {});
}

using Key = std::array<uint8_t, 32>;

Call encrypted_open(const TempDir& dir, const char* device, const Key& key, cv_engine** engine) {
    return call([&](char** o) {
        return cv_engine_open_workspace_encrypted(dir.root().c_str(), dir.state().c_str(), device, kWs,
                                                  key.data(), 32, engine, o);
    });
}

void check_error(const Call& c, cv_status status) {
    CV_CHECK_EQ(c.status, status);
    CV_REQUIRE(c.json.contains("error"));
    CV_CHECK_EQ(c.json["error"]["code"], cv_status_name(status));
    CV_CHECK(c.json["error"]["message"].is_string());
}

struct Engine {
    TempDir dir;
    cv_engine* e = nullptr;
    explicit Engine(const char* dev = kDevA, const char* ws = kWs) {
        char* info = nullptr;
        cv_status st = cv_engine_open_workspace(dir.root().c_str(), dir.state().c_str(), dev, ws, &e, &info);
        if (st != CV_OK) std::fprintf(stderr, "open failed: %s\n", info ? info : "?");
        cv_string_free(info);
    }
    Engine(const char* dev, const Key& key) { encrypted_open(dir, dev, key, &e); }
    ~Engine() { cv_engine_close(e); }
};

}  // namespace

CV_TEST(library_basics) {
    CV_CHECK_EQ(cv_abi_version(), CV_ABI_VERSION);
    CV_CHECK_EQ(std::string(cv_status_name(CV_OK)), std::string("ok"));
    CV_CHECK_EQ(std::string(cv_status_name(CV_ERR_STACK_UNDERFLOW)), std::string("stack_underflow"));
    CV_CHECK_EQ(std::string(cv_status_name(CV_ERR_CRYPTO)), std::string("crypto_error"));
    CV_CHECK_EQ(std::string(cv_status_name(CV_ERR_INTERNAL)), std::string("internal"));
    CV_CHECK_EQ(std::string(cv_status_name(1234)), std::string("unknown"));
    cv_string_free(nullptr);  // must be a no-op
    cv_cancel_token* t = cv_cancel_token_new();
    CV_REQUIRE(t != nullptr);
    cv_cancel_token_cancel(t);
    cv_cancel_token_cancel(nullptr);
    cv_cancel_token_free(t);
    cv_cancel_token_free(nullptr);
    cv_engine_close(nullptr);
}

CV_TEST(null_and_malformed_arguments_never_crash) {
    char* out = reinterpret_cast<char*>(0x1);
    CV_CHECK_EQ(cv_execute(nullptr, "{}", &out), CV_ERR_INVALID_ARGUMENT);
    Json err = take(out);
    CV_CHECK_EQ(err["error"]["code"].get<std::string>(), std::string("invalid_argument"));
    CV_CHECK_EQ(cv_history(nullptr, nullptr), CV_ERR_INVALID_ARGUMENT);

    cv_engine* e = reinterpret_cast<cv_engine*>(0x1);
    CV_CHECK_EQ(cv_engine_open(nullptr, nullptr, nullptr, &e), CV_ERR_INVALID_ARGUMENT);
    CV_CHECK(e == nullptr);
    TempDir d;
    CV_CHECK_EQ(cv_engine_open(d.root().c_str(), d.state().c_str(), "not-a-uuid", &e), CV_ERR_INVALID_ARGUMENT);
    auto bad = call([&](char** o) { return cv_engine_open_workspace("/definitely/missing", d.state().c_str(), kDevA, nullptr, &e, o); });
    CV_CHECK_EQ(bad.status, CV_ERR_NOT_FOUND);
    CV_CHECK(bad.json["error"]["message"].is_string());

    Engine en;
    CV_REQUIRE(en.e != nullptr);
    auto c = call([&](char** o) { return cv_execute(en.e, "{not json", o); });
    CV_CHECK_EQ(c.status, CV_ERR_SERIALIZATION);
    c = call([&](char** o) { return cv_execute(en.e, "{\"kind\":\"create\"}", o); });
    CV_CHECK(c.status != CV_OK);
    CV_CHECK(c.json.contains("error"));
    c = call([&](char** o) { return cv_sync_ack(en.e, "{\"not\":\"array\"}", o); });
    CV_CHECK_EQ(c.status, CV_ERR_INVALID_ARGUMENT);
    c = call([&](char** o) { return cv_sync_import(en.e, "[{\"id\":1}]", o); });
    CV_CHECK(c.status != CV_OK);
}

CV_TEST(open_reports_workspace_info) {
    TempDir d;
    cv_engine* e = nullptr;
    auto r = call([&](char** o) { return cv_engine_open_workspace(d.root().c_str(), d.state().c_str(), kDevA, kWs, &e, o); });
    CV_REQUIRE(r.status == CV_OK);
    CV_CHECK_EQ(r.json["workspace_id"].get<std::string>(), std::string(kWs));
    CV_CHECK_EQ(r.json["head"], r.json["root_version_id"]);
    auto info = call([&](char** o) { return cv_workspace_info(e, o); });
    CV_CHECK_EQ(info.json["version_count"].get<int>(), 1);
    cv_engine_close(e);

    // The legacy entry point reopens the same state dir and keeps its workspace id.
    CV_REQUIRE(cv_engine_open(d.root().c_str(), d.state().c_str(), kDevA, &e) == CV_OK);
    info = call([&](char** o) { return cv_workspace_info(e, o); });
    CV_CHECK_EQ(info.json["workspace_id"].get<std::string>(), std::string(kWs));
    cv_engine_close(e);
}

CV_TEST(execute_undo_redo_round_trip) {
    Engine en;
    CV_REQUIRE(en.e != nullptr);
    auto c = exec(en.e, create("docs/a.md", "hello"));
    CV_REQUIRE(c.status == CV_OK);
    CV_CHECK_EQ(c.json["operation"]["kind"].get<std::string>(), std::string("create"));
    CV_CHECK_EQ(c.json["operation"]["path"].get<std::string>(), std::string("docs/a.md"));
    CV_CHECK(c.json["stacks"]["can_undo"].get<bool>());
    CV_CHECK_EQ(slurp(en.dir.path / "work/docs/a.md"), std::string("hello"));

    auto e2 = exec(en.e, edit("docs/a.md", "world"));
    CV_REQUIRE(e2.status == CV_OK);
    auto u = call([&](char** o) { return cv_undo(en.e, o); });
    CV_REQUIRE(u.status == CV_OK);
    CV_CHECK_EQ(u.json["operation"]["reverts_operation_id"], e2.json["operation"]["id"]);
    CV_CHECK_EQ(slurp(en.dir.path / "work/docs/a.md"), std::string("hello"));
    auto s = call([&](char** o) { return cv_stack_state(en.e, o); });
    CV_CHECK_EQ(s.json["redo"].size(), std::size_t{1});
    auto r = call([&](char** o) { return cv_redo(en.e, o); });
    CV_REQUIRE(r.status == CV_OK);
    CV_CHECK_EQ(slurp(en.dir.path / "work/docs/a.md"), std::string("world"));

    // Underflow is a clean error with the contract's error JSON.
    CV_REQUIRE(call([&](char** o) { return cv_undo(en.e, o); }).status == CV_OK);
    CV_REQUIRE(call([&](char** o) { return cv_undo(en.e, o); }).status == CV_OK);
    auto uf = call([&](char** o) { return cv_undo(en.e, o); });
    CV_CHECK_EQ(uf.status, CV_ERR_STACK_UNDERFLOW);
    CV_CHECK_EQ(uf.json["error"]["code"].get<std::string>(), std::string("stack_underflow"));
}

CV_TEST(history_branch_checkout_compare_restore) {
    Engine en;
    auto v1 = exec(en.e, create("a.txt", "one\n"));
    CV_REQUIRE(v1.status == CV_OK);
    auto v2 = exec(en.e, edit("a.txt", "two\n"));
    CV_REQUIRE(v2.status == CV_OK);
    std::string id1 = v1.json["operation"]["version_id"], id2 = v2.json["operation"]["version_id"];

    auto h = call([&](char** o) { return cv_history(en.e, o); });
    CV_REQUIRE(h.status == CV_OK);
    CV_CHECK_EQ(h.json["head"].get<std::string>(), id2);
    CV_CHECK_EQ(h.json["versions"].size(), std::size_t{3});
    CV_CHECK_EQ(h.json["branches"].size(), std::size_t{1});

    auto b = call([&](char** o) { return cv_branch_create(en.e, "experiment", id1.c_str(), o); });
    CV_REQUIRE(b.status == CV_OK);
    CV_CHECK_EQ(b.json["name"].get<std::string>(), std::string("experiment"));
    CV_CHECK_EQ(b.json["head_version_id"].get<std::string>(), id1);
    CV_CHECK_EQ(call([&](char** o) { return cv_branch_create(en.e, "experiment", nullptr, o); }).status, CV_ERR_ALREADY_EXISTS);

    auto cmp = call([&](char** o) { return cv_compare(en.e, id1.c_str(), id2.c_str(), o); });
    CV_REQUIRE(cmp.status == CV_OK);
    CV_CHECK_EQ(cmp.json["files"][0]["status"].get<std::string>(), std::string("modified"));

    struct Progress {
        int calls = 0;
        std::string last_phase;
    } prog;
    auto cb = [](void* ud, const char* phase, uint64_t, uint64_t) {
        auto* p = static_cast<Progress*>(ud);
        ++p->calls;
        p->last_phase = phase;
    };
    auto co = call([&](char** o) { return cv_checkout(en.e, id1.c_str(), nullptr, cb, &prog, o); });
    CV_REQUIRE(co.status == CV_OK);
    CV_CHECK_EQ(co.json["head"].get<std::string>(), id1);
    CV_CHECK(prog.calls > 0);
    CV_CHECK_EQ(prog.last_phase, std::string("restore"));
    CV_CHECK_EQ(slurp(en.dir.path / "work/a.txt"), std::string("one\n"));

    // A pre-cancelled token stops a long operation with CV_ERR_CANCELLED.
    cv_cancel_token* tok = cv_cancel_token_new();
    cv_cancel_token_cancel(tok);
    auto cc = call([&](char** o) { return cv_checkout(en.e, id2.c_str(), tok, nullptr, nullptr, o); });
    CV_CHECK_EQ(cc.status, CV_ERR_CANCELLED);
    auto cs = call([&](char** o) { return cv_snapshot(en.e, tok, nullptr, nullptr, o); });
    CV_CHECK_EQ(cs.status, CV_ERR_CANCELLED);
    cv_cancel_token_free(tok);

    auto rs = call([&](char** o) { return cv_restore(en.e, id2.c_str(), "a.txt", nullptr, nullptr, nullptr, o); });
    CV_REQUIRE(rs.status == CV_OK);
    CV_CHECK_EQ(rs.json["operation"]["kind"].get<std::string>(), std::string("restore"));
    CV_CHECK_EQ(rs.json["operations"].size(), std::size_t{1});
    CV_CHECK_EQ(slurp(en.dir.path / "work/a.txt"), std::string("two\n"));
    auto again = call([&](char** o) { return cv_restore(en.e, id2.c_str(), nullptr, nullptr, nullptr, nullptr, o); });
    CV_CHECK_EQ(again.status, CV_ERR_INVALID_STATE);

    auto snap = call([&](char** o) { return cv_snapshot(en.e, nullptr, nullptr, nullptr, o); });
    CV_REQUIRE(snap.status == CV_OK);
    CV_CHECK_EQ(snap.json["entries"].size(), std::size_t{1});
    CV_CHECK(snap.json["manifest_hash"].get<std::string>().rfind("sha256:", 0) == 0);

    auto v = call([&](char** o) { return cv_verify(en.e, o); });
    CV_REQUIRE(v.status == CV_OK);
    CV_CHECK(v.json["ok"].get<bool>());
}

CV_TEST(cancel_directory_walk_before_snapshot_or_restore) {
    Engine en;
    CV_REQUIRE(en.e != nullptr);
    auto info = call([&](char** o) { return cv_workspace_info(en.e, o); });
    CV_REQUIRE(info.status == CV_OK);
    const auto root = info.json["head"].get<std::string>();
    for (int i = 0; i < 150; ++i)
        std::ofstream(en.dir.path / "work" / std::to_string(i)) << "local";
    auto cancel_scan = [](void* token, const char* phase, uint64_t done, uint64_t total) {
        if (std::string(phase) == "scan" && done > 0 && total == 0)
            cv_cancel_token_cancel(static_cast<cv_cancel_token*>(token));
    };
    auto* token = cv_cancel_token_new();
    auto snap = call([&](char** o) { return cv_snapshot(en.e, token, cancel_scan, token, o); });
    cv_cancel_token_free(token);
    CV_CHECK_EQ(snap.status, CV_ERR_CANCELLED);
    token = cv_cancel_token_new();
    auto restore = call([&](char** o) {
        return cv_restore(en.e, root.c_str(), nullptr, token, cancel_scan, token, o);
    });
    cv_cancel_token_free(token);
    CV_CHECK_EQ(restore.status, CV_ERR_CANCELLED);
    CV_CHECK_EQ(slurp(en.dir.path / "work/0"), std::string("local"));
}

CV_TEST(sync_between_two_engines) {
    Engine a(kDevA), b(kDevB);
    CV_REQUIRE(exec(a.e, create("a.txt", "A")).status == CV_OK);
    auto pending = call([&](char** o) { return cv_sync_pending(a.e, o); });
    CV_REQUIRE(pending.status == CV_OK);
    CV_REQUIRE(pending.json["pending"].size() == 1);
    Json ops = Json::array();
    Json ids = Json::array();
    for (const auto& q : pending.json["pending"]) {
        ops.push_back(q["operation"]);
        ids.push_back(q["operation"]["id"]);
    }
    std::string ops_s = ops.dump(), ids_s = ids.dump();
    auto imp = call([&](char** o) { return cv_sync_import(b.e, ops_s.c_str(), o); });
    CV_REQUIRE(imp.status == CV_OK);
    CV_CHECK_EQ(imp.json["imported"].get<int>(), 1);
    CV_CHECK_EQ(imp.json["delta_stats"]["unavailable_blobs"], 1);
    CV_CHECK_EQ(imp.json["delta_stats"]["uploaded_bytes"], 0);
    CV_CHECK(imp.json["conflict_branches"].empty());
    auto ack = call([&](char** o) { return cv_sync_ack(a.e, ids_s.c_str(), o); });
    CV_REQUIRE(ack.status == CV_OK);
    CV_CHECK_EQ(ack.json["acked"].get<int>(), 1);
    CV_CHECK_EQ(ack.json["delta_stats"]["logical_bytes_changed"], 1);
    CV_CHECK_EQ(ack.json["delta_stats"]["uploaded_bytes"], 0);
    CV_CHECK(call([&](char** o) { return cv_sync_pending(a.e, o); }).json["pending"].empty());

    // Divergence becomes a conflict branch on the importing side.
    CV_REQUIRE(exec(a.e, create("x.txt", "A")).status == CV_OK);
    CV_REQUIRE(exec(b.e, create("y.txt", "B")).status == CV_OK);
    ops = Json::array();
    const Call again = call([&](char** o) { return cv_sync_pending(a.e, o); });
    for (const auto& q : again.json["pending"]) ops.push_back(q["operation"]);
    ops_s = ops.dump();
    auto c = call([&](char** o) { return cv_sync_import(b.e, ops_s.c_str(), o); });
    CV_REQUIRE(c.status == CV_OK);
    CV_REQUIRE(c.json["conflict_branches"].size() == 1);
    CV_CHECK_EQ(c.json["conflict_branches"][0]["origin"].get<std::string>(), std::string("conflict"));
}

CV_TEST(encrypted_blob_transfer_materializes_remote_history) {
    const Key key{1, 2, 3};
    Engine sender(kDevA, key), receiver(kDevB, key), wrong(kDevB, Key{4});
    CV_REQUIRE(sender.e && receiver.e && wrong.e);
    const std::string bytes("binary\0secret\xff", 14);
    auto created = exec(sender.e, create("file", bytes));
    CV_REQUIRE(created.status == CV_OK);
    const std::string hash = created.json["operation"]["after_hash"];
    // The requested revision no longer exists in the sending working tree.
    CV_REQUIRE(exec(sender.e, edit("file", "a later edit")).status == CV_OK);
    auto exported = call([&](char** o) { return cv_blob_export(sender.e, hash.c_str(), o); });
    CV_REQUIRE(exported.status == CV_OK);
    const std::string payload = exported.json["blob_base64"];
    CV_REQUIRE(payload.size() > 80);
    CV_CHECK(payload != b64(bytes));
    CV_CHECK(exported.json.dump().find(hash.substr(7)) == std::string::npos);
    const auto stored = sender.dir.path / "state/store/blobs" / hash.substr(7, 2) / hash.substr(9);
    CV_CHECK_EQ(b64(slurp(stored)), payload);
    auto info = call([&](char** o) { return cv_blob_info(receiver.e, hash.c_str(), o); });
    CV_REQUIRE(info.status == CV_OK);
    CV_CHECK_EQ(info.json["present"], false);
    CV_CHECK_EQ(info.json["address"], exported.json["address"]);
    CV_CHECK_EQ(info.json["key_id"], exported.json["key_id"]);
    CV_CHECK(info.json["key_id"] != "none");
    CV_CHECK(call([&](char** o) { return cv_blob_info(wrong.e, hash.c_str(), o); }).json["address"] != info.json["address"]);

    auto receive = [&](cv_engine* e, const std::string& data) {
        return call([&](char** o) { return cv_blob_import(e, hash.c_str(), data.c_str(), o); });
    };
    check_error(receive(wrong.e, payload), CV_ERR_CRYPTO);
    auto corrupt = payload;
    corrupt[80] = corrupt[80] == 'A' ? 'B' : 'A';
    check_error(receive(receiver.e, corrupt), CV_ERR_CRYPTO);
    check_error(receive(receiver.e, b64(bytes)), CV_ERR_CRYPTO);
    check_error(call([&](char** o) { return cv_blob_export(receiver.e, hash.c_str(), o); }), CV_ERR_NOT_FOUND);
    auto imported = receive(receiver.e, payload);
    CV_REQUIRE(imported.status == CV_OK);
    CV_CHECK_EQ(imported.json["present"], true);
    CV_CHECK_EQ(imported.json["address"], info.json["address"]);
    CV_CHECK(!fs::exists(receiver.dir.path / "work/file"));
    CV_CHECK(call([&](char** o) { return cv_sync_pending(receiver.e, o); }).json["pending"].empty());

    cv_engine_close(receiver.e);
    receiver.e = nullptr;
    CV_REQUIRE(encrypted_open(receiver.dir, kDevB, key, &receiver.e).status == CV_OK);
    const auto pending = call([&](char** o) { return cv_sync_pending(sender.e, o); });
    CV_REQUIRE(pending.status == CV_OK);
    CV_REQUIRE(pending.json["pending"].size() == 2);
    const auto ops = Json::array({pending.json["pending"][0]["operation"]}).dump();
    auto result = call([&](char** o) { return cv_sync_import(receiver.e, ops.c_str(), o); });
    CV_REQUIRE(result.status == CV_OK);
    CV_CHECK_EQ(slurp(receiver.dir.path / "work/file"), bytes);
    CV_CHECK_EQ(call([&](char** o) { return cv_blob_export(receiver.e, hash.c_str(), o); }).json, exported.json);

    // The receiver can also check out an older version solely from imported content.
    const auto& next = pending.json["pending"][1]["operation"];
    const std::string next_hash = next["after_hash"];
    auto edited = call([&](char** o) { return cv_blob_export(sender.e, next_hash.c_str(), o); });
    CV_REQUIRE(edited.status == CV_OK);
    const std::string next_blob = edited.json["blob_base64"];
    CV_REQUIRE(call([&](char** o) { return cv_blob_import(receiver.e, next_hash.c_str(), next_blob.c_str(), o); }).status == CV_OK);
    const auto edits = Json::array({next}).dump();
    CV_REQUIRE(call([&](char** o) { return cv_sync_import(receiver.e, edits.c_str(), o); }).status == CV_OK);
    CV_CHECK_EQ(slurp(receiver.dir.path / "work/file"), "a later edit");
    const std::string version = created.json["operation"]["version_id"];
    auto checkout = call([&](char** o) { return cv_checkout(receiver.e, version.c_str(), nullptr, nullptr, nullptr, o); });
    CV_REQUIRE(checkout.status == CV_OK);
    CV_CHECK_EQ(slurp(receiver.dir.path / "work/file"), bytes);
}

CV_TEST(blob_abi_legacy_and_error_json) {
    Engine a, b(kDevB);
    auto created = exec(a.e, create("file", ""));
    CV_REQUIRE(created.status == CV_OK);
    const std::string hash = created.json["operation"]["after_hash"];
    auto out = call([&](char** o) { return cv_blob_export(a.e, hash.c_str(), o); });
    CV_REQUIRE(out.status == CV_OK);
    CV_CHECK_EQ(out.json["address"], hash.substr(7));
    CV_CHECK_EQ(out.json["key_id"], "none");
    CV_CHECK_EQ(out.json["blob_base64"], "");
    CV_CHECK_EQ(cv_blob_info(a.e, hash.c_str(), nullptr), CV_ERR_INVALID_ARGUMENT);
    check_error(call([&](char** o) { return cv_blob_info(nullptr, hash.c_str(), o); }), CV_ERR_INVALID_ARGUMENT);
    check_error(call([&](char** o) { return cv_blob_info(a.e, "../bad", o); }), CV_ERR_INVALID_ARGUMENT);
    check_error(call([&](char** o) { return cv_blob_export(a.e, nullptr, o); }), CV_ERR_INVALID_ARGUMENT);
    check_error(call([&](char** o) { return cv_blob_import(b.e, hash.c_str(), nullptr, o); }), CV_ERR_INVALID_ARGUMENT);
    check_error(call([&](char** o) { return cv_blob_import(b.e, hash.c_str(), "!!!!", o); }), CV_ERR_INVALID_ARGUMENT);
    check_error(call([&](char** o) { return cv_blob_import(b.e, hash.c_str(), "YQ==", o); }), CV_ERR_INTEGRITY);
    check_error(call([&](char** o) { return cv_blob_export(b.e, hash.c_str(), o); }), CV_ERR_NOT_FOUND);
    CV_CHECK_EQ(call([&](char** o) { return cv_blob_import(b.e, hash.c_str(), "", o); }).status, CV_OK);
    CV_CHECK_EQ(call([&](char** o) { return cv_blob_export(b.e, hash.c_str(), o); }).json, out.json);
}

CV_TEST(encrypted_open_rejects_missing_wrong_or_mismatched_keys) {
    TempDir dir;
    cv_engine* e = nullptr;
    Key key;
    key.fill('k');
    auto open = [&](const uint8_t* data, uint32_t size) {
        return call([&](char** o) { return cv_engine_open_workspace_encrypted(
            dir.root().c_str(), dir.state().c_str(), kDevA, kWs, data, size, &e, o); });
    };
    check_error(open(nullptr, 32), CV_ERR_INVALID_ARGUMENT);
    check_error(open(key.data(), 31), CV_ERR_INVALID_ARGUMENT);
    CV_CHECK(e == nullptr);
    CV_REQUIRE(encrypted_open(dir, kDevA, key, &e).status == CV_OK);
    cv_engine_close(e);
    CV_CHECK(slurp(dir.path / "state/config.json").find(std::string(32, 'k')) == std::string::npos);
    check_error(encrypted_open(dir, kDevA, Key{9}, &e), CV_ERR_CRYPTO);
    CV_CHECK(e == nullptr);
    check_error(call([&](char** o) { return cv_engine_open_workspace(
        dir.root().c_str(), dir.state().c_str(), kDevA, kWs, &e, o); }), CV_ERR_CRYPTO);
    CV_CHECK(e == nullptr);
    TempDir plain;
    CV_REQUIRE(cv_engine_open_workspace(plain.root().c_str(), plain.state().c_str(), kDevA, kWs, &e, nullptr) == CV_OK);
    cv_engine_close(e);
    check_error(encrypted_open(plain, kDevA, key, &e), CV_ERR_CRYPTO);
    CV_CHECK(e == nullptr);
}

CV_TEST(delta_stats_snapshot_and_sync_receipts) {
    const Key key{7};
    Engine a(kDevA, key), b(kDevB, key);
    CV_REQUIRE(exec(a.e, create("a", "same")).status == CV_OK);
    CV_REQUIRE(exec(a.e, create("b", "same")).status == CV_OK);
    auto snapshot = [&] { return call([&](char** o) { return cv_snapshot(a.e, nullptr, nullptr, nullptr, o); }); };
    auto first = snapshot();
    CV_REQUIRE(first.status == CV_OK);
    CV_CHECK_EQ(first.json["delta_stats"]["logical_bytes_changed"], 8);
    CV_CHECK_EQ(first.json["delta_stats"]["reused_chunk_bytes"], 8);  // already stored by create
    cv_engine_close(a.e);
    a.e = nullptr;
    CV_REQUIRE(encrypted_open(a.dir, kDevA, key, &a.e).status == CV_OK);
    CV_CHECK_EQ(snapshot().json["delta_stats"]["logical_bytes_changed"], 0);

    auto pending = call([&](char** o) { return cv_sync_pending(a.e, o); });
    CV_REQUIRE(pending.status == CV_OK);
    auto stats = pending.json["delta_stats"];
    CV_CHECK_EQ(stats["logical_bytes_changed"], 8);
    CV_CHECK_EQ(stats["new_chunk_bytes"], 4);
    CV_CHECK_EQ(stats["reused_chunk_bytes"], 4);
    CV_CHECK_EQ(stats["uploaded_bytes"], 0);
    Json ids = Json::array(), ops = Json::array();
    for (const auto& q : pending.json["pending"]) {
        ids.push_back(q["operation"]["id"]);
        ops.push_back(q["operation"]);
    }
    const std::string hash = ops[0]["after_hash"];
    auto exported = call([&](char** o) { return cv_blob_export(a.e, hash.c_str(), o); });
    const std::string payload = exported.json["blob_base64"];
    CV_REQUIRE(call([&](char** o) { return cv_blob_import(b.e, hash.c_str(), payload.c_str(), o); }).status == CV_OK);
    auto receive = [&] { return call([&](char** o) { return cv_sync_import(b.e, ops.dump().c_str(), o); }); };
    CV_CHECK_EQ(receive().json["delta_stats"], stats);
    CV_CHECK_EQ(receive().json["delta_stats"]["logical_bytes_changed"], 0);
    auto ack = [&](Json hashes) {
        auto request = Json{{"ids", ids}, {"uploaded_hashes", hashes}}.dump();
        return call([&](char** o) { return cv_sync_ack(a.e, request.c_str(), o); });
    };
    check_error(ack(Json::array({"bad"})), CV_ERR_INVALID_ARGUMENT);
    auto result = ack(Json::array({hash, hash}));
    CV_REQUIRE(result.status == CV_OK);
    CV_CHECK_EQ(result.json["acked"], 2);
    stats["uploaded_bytes"] = 64;  // one object including the CVB1 envelope
    CV_CHECK_EQ(result.json["delta_stats"], stats);
    CV_CHECK_EQ(ack(Json::array({hash})).json["delta_stats"]["uploaded_bytes"], 0);
    auto duplicate = exec(a.e, create("c", "same"));
    CV_REQUIRE(duplicate.status == CV_OK);
    ids = Json::array({duplicate.json["operation"]["id"]});
    auto reused = ack(Json::array());
    CV_CHECK_EQ(reused.json["delta_stats"]["new_chunk_bytes"], 0);
    CV_CHECK_EQ(reused.json["delta_stats"]["reused_chunk_bytes"], 4);
    CV_CHECK_EQ(reused.json["delta_stats"]["uploaded_bytes"], 0);
}

CV_TEST(log_sink_receives_messages) {
    struct Sink {
        int count = 0;
    } sink;
    cv_set_log_sink([](void* ud, int32_t, const char*, const char*) { ++static_cast<Sink*>(ud)->count; }, &sink, 0);
    {
        Engine en;  // opening a new workspace logs at info level
        CV_CHECK(en.e != nullptr);
    }
    cv_set_log_sink(nullptr, nullptr, 0);
    CV_CHECK(sink.count > 0);
}

CV_TEST(automatic_capture_abi_lifecycle) {
    using namespace std::chrono_literals;
    Engine e;
    auto control = [&](auto f) { return call([&](char** out) { return f(e.e, out); }); };
    auto start = [&](const char* options) {
        return call([&](char** out) { return cv_capture_start(e.e, options, out); });
    };
    CV_CHECK_EQ(control(cv_capture_status).json["running"], false);
    check_error(control(cv_capture_pause), CV_ERR_INVALID_STATE);
    check_error(start("{bad"), CV_ERR_SERIALIZATION);
    check_error(start(R"({"debounce_ms":-1})"), CV_ERR_INVALID_ARGUMENT);
    check_error(start(R"({"poll_interval_ms":0})"), CV_ERR_INVALID_ARGUMENT);
    CV_REQUIRE(start(R"({"poll_interval_ms":20,"debounce_ms":25})").status == CV_OK);
    check_error(start(nullptr), CV_ERR_INVALID_STATE);
    CV_REQUIRE(control(cv_capture_pause).json["paused"] == true);
    std::ofstream(e.dir.path / "work/saved.txt") << "hello";
    CV_CHECK_EQ(control(cv_capture_status).json["captured"], 0);
    CV_REQUIRE(control(cv_capture_resume).status == CV_OK);
    auto deadline = std::chrono::steady_clock::now() + 5s;
    while (control(cv_capture_status).json["captured"] == 0 && std::chrono::steady_clock::now() < deadline)
        std::this_thread::sleep_for(10ms);
    auto stopped = control(cv_capture_stop);
    CV_REQUIRE(stopped.status == CV_OK);
    CV_CHECK_EQ(stopped.json["running"], false);
    CV_CHECK_EQ(stopped.json["captured"], 1);
    CV_CHECK_EQ(stopped.json["errors"], 0);
    auto pending = control(cv_sync_pending);
    CV_REQUIRE(pending.json["pending"].size() == 1);
    CV_CHECK_EQ(pending.json["pending"][0]["operation"]["path"], "saved.txt");
    CV_REQUIRE(control(cv_undo).status == CV_OK);
    CV_CHECK(!fs::exists(e.dir.path / "work/saved.txt"));
    CV_REQUIRE(start(nullptr).status == CV_OK);
    CV_REQUIRE(control(cv_capture_pause).status == CV_OK);
    // Closing a paused engine must wake and join the worker.
}

CV_TEST_MAIN()
