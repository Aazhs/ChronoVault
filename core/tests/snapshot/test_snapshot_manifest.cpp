#include "snapshot_test_util.h"
#include "test_harness.h"

#include "chronovault/sha256.h"
#include "chronovault/snapshot/file_content_store.h"
#include "chronovault/snapshot/local_fs.h"
#include "chronovault/snapshot/manifest.h"
#include "chronovault/uuid.h"

#include <atomic>
#include <fstream>
#include <set>

using namespace chronovault;
using sntest::TempDir;
namespace fs = std::filesystem;

namespace {
const ChunkerConfig kSmall{256, 1024, 4096};

void populate(IWorkspaceFs& w) {
    CV_CHECK(w.write("readme.md", to_bytes("# hi\n")).ok());
    CV_CHECK(w.write("src/main.cpp", sntest::random_bytes(50000, 1)).ok());
    CV_CHECK(w.write("src/util/empty.txt", {}).ok());
    CV_CHECK(w.write("data/blob.bin", sntest::random_bytes(200000, 2)).ok());
}

SnapshotManifest make(IWorkspaceFs& w, IContentStore& s, const LongOpContext& ctx = {}) {
    auto m = create_snapshot(w, s, new_id(), std::nullopt, ctx, kSmall);
    CV_CHECK(m.ok());
    return m.ok() ? m.value() : SnapshotManifest{};
}
} // namespace

CV_TEST(snapshot_builds_sorted_manifest) {
    MemoryWorkspaceFs w;
    MemoryContentStore s;
    populate(w);
    auto m = make(w, s);
    CV_REQUIRE(m.entries.size() == 4);
    CV_CHECK_EQ(m.entries[0].path, std::string("data/blob.bin"));
    CV_CHECK_EQ(m.entries[3].path, std::string("src/util/empty.txt"));
    CV_CHECK_EQ(m.total_size, std::uint64_t{5 + 50000 + 0 + 200000});
    CV_CHECK(m.entries[3].chunks.empty());
    CV_CHECK(m.entries[0].chunks.size() > 10);
    CV_CHECK(verify_manifest(m).ok());
    CV_CHECK_EQ(m.manifest_hash, compute_manifest_hash(m.entries));
}

CV_TEST(manifest_hash_is_deterministic_and_content_sensitive) {
    MemoryWorkspaceFs w;
    MemoryContentStore s;
    populate(w);
    auto a = make(w, s);
    auto b = make(w, s);
    CV_CHECK(a.id != b.id);
    CV_CHECK_EQ(a.manifest_hash, b.manifest_hash);
    CV_CHECK(w.write("readme.md", to_bytes("# ho\n")).ok());
    auto c = make(w, s);
    CV_CHECK(c.manifest_hash != a.manifest_hash);
    auto d = diff_manifests(a, c);
    CV_CHECK(d.added.empty() && d.removed.empty());
    CV_REQUIRE(d.modified.size() == 1);
    CV_CHECK_EQ(d.modified[0], std::string("readme.md"));
    CV_CHECK(w.write("new.txt", to_bytes("n")).ok());
    CV_CHECK(w.remove("readme.md").ok());
    auto e = diff_manifests(a, make(w, s));
    CV_CHECK_EQ(e.added.size(), std::size_t{1});
    CV_CHECK_EQ(e.removed.size(), std::size_t{1});
    CV_CHECK(diff_manifests(a, a).empty());
    CV_CHECK_EQ(manifest_hashes(a).size(), std::size_t{4});
}

CV_TEST(manifest_json_roundtrip_and_tamper) {
    MemoryWorkspaceFs w;
    MemoryContentStore s;
    populate(w);
    auto m = create_snapshot(w, s, new_id(), new_id(), {}, kSmall);
    CV_REQUIRE(m.ok());
    Json j = manifest_to_json(*m);
    auto back = manifest_from_json(parse_json(j.dump()).value());
    CV_REQUIRE(back.ok());
    CV_CHECK(*back == *m);

    auto expect = [&](Json bad, ErrorCode code) {
        auto r = manifest_from_json(bad);
        CV_CHECK(!r.ok());
        if (!r.ok() && r.code() != code) std::fprintf(stderr, "    got %s: %s\n", std::string(to_string(r.code())).c_str(), r.error().message.c_str());
        if (!r.ok()) CV_CHECK_EQ(r.code(), code);
    };
    { Json b = j; b["entries"][0]["hash"] = "sha256:" + std::string(64, '0'); expect(b, ErrorCode::integrity_failure); }
    { Json b = j; b["entries"][0]["path"] = "aaa"; expect(b, ErrorCode::integrity_failure); }
    { Json b = j; b["entries"][0]["chunks"][1]["offset"] = 1; expect(b, ErrorCode::integrity_failure); }
    { Json b = j; b["entries"][0]["chunks"][0]["size"] = 1; expect(b, ErrorCode::integrity_failure); }
    { Json b = j; b["manifest_hash"] = "sha256:" + std::string(64, 'f'); expect(b, ErrorCode::integrity_failure); }
    { Json b = j; b["manifest_hash"] = "nothash"; expect(b, ErrorCode::integrity_failure); }
    { Json b = j; b["total_size"] = 1; expect(b, ErrorCode::integrity_failure); }
    { Json b = j; std::swap(b["entries"][0], b["entries"][1]); expect(b, ErrorCode::integrity_failure); }
    { Json b = j; b["entries"].push_back(b["entries"][3]); expect(b, ErrorCode::integrity_failure); }
    { Json b = j; b["entries"][0]["path"] = "../x"; expect(b, ErrorCode::integrity_failure); }
    { Json b = j; b["entries"][0]["path"] = "a//b"; expect(b, ErrorCode::integrity_failure); }
    { Json b = j; b["entries"][1]["chunks"][0]["hash"] = "sha256:XYZ"; expect(b, ErrorCode::integrity_failure); }
    { Json b = j; b.erase("entries"); expect(b, ErrorCode::serialization_error); }
    { Json b = j; b["total_size"] = "big"; expect(b, ErrorCode::serialization_error); }
    { Json b = j; b["entries"][0]["size"] = -1; expect(b, ErrorCode::serialization_error); }
    expect(Json::array(), ErrorCode::serialization_error);
    { Json b = j; b["version_id"] = nullptr; CV_CHECK(manifest_from_json(b).ok()); }
}

CV_TEST(snapshot_cancel_mid_run) {
    MemoryWorkspaceFs w;
    MemoryContentStore s;
    populate(w);
    CancelToken tok;
    LongOpContext ctx;
    ctx.cancel = &tok;
    int calls = 0;
    ctx.progress = [&](std::string_view phase, std::uint64_t, std::uint64_t) {
        if (phase == "hash" && ++calls == 5) tok.cancel();
    };
    auto m = create_snapshot(w, s, new_id(), std::nullopt, ctx, kSmall);
    CV_CHECK(!m.ok());
    CV_CHECK_EQ(m.code(), ErrorCode::cancelled);

    CancelToken pre;
    pre.cancel();
    LongOpContext ctx2;
    ctx2.cancel = &pre;
    CV_CHECK_EQ(create_snapshot(w, s, new_id(), std::nullopt, ctx2, kSmall).code(), ErrorCode::cancelled);
}

CV_TEST(snapshot_progress_reported) {
    MemoryWorkspaceFs w;
    MemoryContentStore s;
    populate(w);
    int scan = 0, hash = 0;
    std::uint64_t last_done = 0, last_total = 0;
    LongOpContext ctx;
    ctx.progress = [&](std::string_view phase, std::uint64_t done, std::uint64_t total) {
        if (phase == "scan") ++scan;
        if (phase == "hash") {
            ++hash;
            last_done = done;
            last_total = total;
        }
    };
    auto m = make(w, s, ctx);
    CV_CHECK_EQ(scan, 1);
    CV_CHECK(hash > 0);
    CV_CHECK_EQ(last_done, m.total_size);
    CV_CHECK_EQ(last_total, m.total_size);
}

CV_TEST(snapshot_rejects_bad_arguments) {
    MemoryWorkspaceFs w;
    MemoryContentStore s;
    CV_CHECK_EQ(create_snapshot(w, s, "not-a-uuid").code(), ErrorCode::invalid_argument);
    CV_CHECK_EQ(create_snapshot(w, s, new_id(), "bad").code(), ErrorCode::invalid_argument);
    CV_CHECK_EQ(create_snapshot(w, s, new_id(), std::nullopt, {}, (ChunkerConfig{0, 0, 0})).code(),
                ErrorCode::invalid_argument);
    auto empty = create_snapshot(w, s, new_id());
    CV_REQUIRE(empty.ok());
    CV_CHECK(empty->entries.empty());
    CV_CHECK(verify_manifest(*empty).ok());
}

CV_TEST(restore_into_empty_dir_reproduces_files) {
    TempDir src, dst, state;
    LocalWorkspaceFs w(src.path);
    populate(w);
    CV_CHECK(w.write(".chronovault/ignored", to_bytes("x")).ok());
    auto store = FileContentStore::open(state.path).value();
    auto m = create_snapshot(w, *store, new_id(), std::nullopt, {}, kSmall);
    CV_REQUIRE(m.ok());
    CV_CHECK_EQ(m->entries.size(), std::size_t{4});

    LocalWorkspaceFs out(dst.path / "restored");
    CV_REQUIRE(restore_snapshot(*m, *store, out).ok());
    auto a = w.list_files().value();
    auto b = out.list_files().value();
    CV_CHECK_EQ(a.size(), std::size_t{4});
    CV_CHECK_EQ(b.size(), std::size_t{4});
    for (const auto& e : m->entries) {
        auto r = out.read(e.path);
        CV_REQUIRE(r.ok());
        CV_CHECK_EQ(content_hash(std::span<const std::uint8_t>(*r)), e.hash);
        CV_CHECK(*r == *w.read(e.path));
    }
    // Re-snapshot of the restored tree has the identical manifest hash.
    auto m2 = create_snapshot(out, *store, new_id(), std::nullopt, {}, kSmall);
    CV_CHECK_EQ(m2->manifest_hash, m->manifest_hash);
    // Single-file read and restore.
    CV_CHECK(*read_file_from_manifest(*m, *store, "readme.md") == to_bytes("# hi\n"));
    CV_CHECK_EQ(read_file_from_manifest(*m, *store, "nope").code(), ErrorCode::not_found);
}

CV_TEST(restore_single_path_and_extraneous_flag) {
    MemoryWorkspaceFs w, out;
    MemoryContentStore s;
    populate(w);
    auto m = make(w, s);
    CV_CHECK(out.write("stale.txt", to_bytes("keep me")).ok());
    CV_CHECK(out.write("readme.md", to_bytes("changed")).ok());

    RestoreOptions one;
    one.path = "readme.md";
    CV_CHECK(restore_snapshot(m, s, out, {}, one).ok());
    CV_CHECK_EQ(to_string(*out.read("readme.md")), std::string("# hi\n"));
    CV_CHECK(!out.exists("data/blob.bin"));
    one.path = "missing";
    CV_CHECK_EQ(restore_snapshot(m, s, out, {}, one).code(), ErrorCode::not_found);
    one.path = "readme.md";
    one.remove_extraneous = true;
    CV_CHECK_EQ(restore_snapshot(m, s, out, {}, one).code(), ErrorCode::invalid_argument);

    CV_CHECK(restore_snapshot(m, s, out).ok());  // default: never deletes
    CV_CHECK(out.exists("stale.txt"));
    RestoreOptions full;
    full.remove_extraneous = true;
    CV_CHECK(restore_snapshot(m, s, out, {}, full).ok());
    CV_CHECK(!out.exists("stale.txt"));
    CV_CHECK_EQ(out.list_files()->size(), std::size_t{4});
}

CV_TEST(restore_verifies_and_does_not_touch_workspace_on_corruption) {
    TempDir src, dst, state;
    LocalWorkspaceFs w(src.path);
    populate(w);
    auto store = FileContentStore::open(state.path).value();
    auto m = create_snapshot(w, *store, new_id(), std::nullopt, {}, kSmall).value();

    // Tampered chunk on disk => integrity_failure, target file not created.
    const auto& victim = m.entries[2];  // src/main.cpp
    {
        std::ofstream f(store->blob_path(victim.chunks[0].hash), std::ios::binary | std::ios::trunc);
        f << "corrupt";
    }
    LocalWorkspaceFs out(dst.path);
    Status st = restore_snapshot(m, *store, out, {}, RestoreOptions{std::string("src/main.cpp"), false});
    CV_CHECK_EQ(st.code(), ErrorCode::integrity_failure);
    CV_CHECK(!out.exists("src/main.cpp"));

    // Tampered manifest => integrity_failure before any write.
    SnapshotManifest bad = m;
    bad.entries[0].hash = "sha256:" + std::string(64, '1');
    CV_CHECK_EQ(restore_snapshot(bad, *store, out).code(), ErrorCode::integrity_failure);
    CV_CHECK(out.list_files()->empty());

    // Missing chunk => not_found in pre-flight, nothing written.
    fs::remove(store->blob_path(m.entries[0].chunks[0].hash));
    CV_CHECK_EQ(restore_snapshot(m, *store, out).code(), ErrorCode::not_found);
    CV_CHECK(out.list_files()->empty());
}

CV_TEST(restore_cancellation) {
    MemoryWorkspaceFs w, out;
    MemoryContentStore s;
    populate(w);
    auto m = make(w, s);
    CancelToken tok;
    tok.cancel();
    LongOpContext ctx;
    ctx.cancel = &tok;
    CV_CHECK_EQ(restore_snapshot(m, s, out, ctx).code(), ErrorCode::cancelled);
    CV_CHECK(out.list_files()->empty());
}

CV_TEST(snapshot_with_encrypted_store_roundtrip) {
    TempDir state;
    MemoryWorkspaceFs w, out;
    populate(w);
    auto store = FileContentStore::open(state.path, std::make_shared<XorTestCipher>("k")).value();
    auto m = create_snapshot(w, *store, new_id(), std::nullopt, {}, kSmall).value();
    CV_CHECK(restore_snapshot(m, *store, out).ok());
    CV_CHECK(*out.read("src/main.cpp") == *w.read("src/main.cpp"));
    auto wrong = FileContentStore::open(state.path, std::make_shared<XorTestCipher>("nope")).value();
    CV_CHECK_EQ(read_file_from_manifest(m, *wrong, "readme.md").code(), ErrorCode::crypto_error);
}

CV_TEST(large_file_snapshot_dedup_and_restore) {
    TempDir src, dst, state;
    LocalWorkspaceFs w(src.path);
    Bytes big = sntest::random_bytes(20u << 20, 5);
    CV_CHECK(w.write("big.bin", big).ok());
    auto store = FileContentStore::open(state.path).value();
    auto m1 = create_snapshot(w, *store, new_id());  // default 16/64/256 KiB
    CV_REQUIRE(m1.ok());
    CV_CHECK(m1->entries[0].chunks.size() > 100);

    // Edit near the start; the second snapshot should add only a few new blobs.
    Bytes edited = to_bytes("inserted-at-start");
    edited.insert(edited.end(), big.begin(), big.end());
    CV_CHECK(w.write("big.bin", edited).ok());
    std::size_t reused = 0;
    auto m2 = create_snapshot(w, *store, new_id());
    CV_REQUIRE(m2.ok());
    std::set<std::string> old_hashes;
    for (auto& c : m1->entries[0].chunks) old_hashes.insert(c.hash);
    for (auto& c : m2->entries[0].chunks) reused += old_hashes.count(c.hash);
    CV_CHECK(reused + 4 >= m2->entries[0].chunks.size());

    LocalWorkspaceFs out(dst.path);
    CV_REQUIRE(restore_snapshot(*m1, *store, out).ok());
    CV_CHECK(*out.read("big.bin") == big);
    CV_REQUIRE(restore_snapshot(*m2, *store, out).ok());
    CV_CHECK(*out.read("big.bin") == edited);
}

CV_TEST(delta_stats_dedup_across_files_and_snapshots) {
    MemoryWorkspaceFs fs;
    MemoryContentStore store;
    auto id = new_id();
    ChunkerConfig chunks{16, 16, 16};
    auto data = sntest::random_bytes(32, 5);
    CV_REQUIRE(fs.write("a", data).ok());
    CV_REQUIRE(fs.write("b", data).ok());
    auto first = create_snapshot(fs, store, id, std::nullopt, {}, chunks).value();
    CV_CHECK_EQ(first.delta_stats, (DeltaStats{64, 32, 32, 0}));
    auto next = create_snapshot(fs, store, id, std::nullopt, {}, chunks, &first).value();
    CV_CHECK_EQ(next.delta_stats, (DeltaStats{0, 0, 64, 0}));
    CV_CHECK_EQ(next.manifest_hash, first.manifest_hash);
    data.back() ^= 1;
    CV_REQUIRE(fs.write("b", data).ok());
    auto changed = create_snapshot(fs, store, id, std::nullopt, {}, chunks, &next).value();
    CV_CHECK_EQ(changed.delta_stats, (DeltaStats{32, 16, 48, 0}));
    auto j = manifest_to_json(changed);
    CV_CHECK_EQ(manifest_from_json(j).value(), changed);
    j["delta_stats"]["uploaded_bytes"] = -1;
    CV_CHECK_EQ(manifest_from_json(j).code(), ErrorCode::serialization_error);
    j.erase("delta_stats");  // old manifest remains valid
    CV_CHECK_EQ(manifest_from_json(j)->manifest_hash, changed.manifest_hash);
}

CV_TEST_MAIN()
