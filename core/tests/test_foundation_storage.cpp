#include "chronovault/path_guard.h"
#include "chronovault/sha256.h"
#include "chronovault/storage.h"
#include "test_harness.h"

#include <filesystem>
#include <fstream>
#include <string>

using namespace chronovault;
namespace fs = std::filesystem;

CV_TEST(sha256_known_vectors) {
    CV_CHECK_EQ(content_hash(std::string_view("")),
                std::string("sha256:e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"));
    CV_CHECK_EQ(content_hash(std::string_view("abc")),
                std::string("sha256:ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"));
    CV_CHECK_EQ(content_hash(std::string_view("abcdbcdecdefdefgefghfghighijhijkijkljklmklmnlmnomnopnopq")),
                std::string("sha256:248d6a61d20638b8e5c026930c3e6039a33ce45964ff2167f6ecedd419db06c1"));
    std::string million(1000000, 'a');
    CV_CHECK_EQ(content_hash(million),
                std::string("sha256:cdc76e5c9914fb9281a1c7e284d73e67f1809a48a497200e046d39ccc7112cd0"));
}

CV_TEST(sha256_incremental_matches_oneshot) {
    std::string data;
    for (int i = 0; i < 1000; ++i) data += std::to_string(i * 7919);
    Sha256 h;
    for (std::size_t i = 0; i < data.size(); i += 13) h.update(std::string_view(data).substr(i, 13));
    CV_CHECK_EQ("sha256:" + Sha256::hex(h.finish()), content_hash(data));
    CV_CHECK(is_valid_content_hash(content_hash(data)));
    CV_CHECK(!is_valid_content_hash("sha256:abc"));
    CV_CHECK(!is_valid_content_hash("md5:" + std::string(64, 'a')));
}

CV_TEST(normalize_relative_path_rules) {
    CV_CHECK_EQ(*normalize_relative_path("a//b/./c/"), std::string("a/b/c"));
    CV_CHECK_EQ(*normalize_relative_path("notes.txt"), std::string("notes.txt"));
    CV_CHECK(normalize_relative_path("../x").code() == ErrorCode::path_outside_workspace);
    CV_CHECK(normalize_relative_path("a/../../x").code() == ErrorCode::path_outside_workspace);
    CV_CHECK(normalize_relative_path("/etc/passwd").code() == ErrorCode::path_outside_workspace);
    CV_CHECK(normalize_relative_path("C:/x").code() == ErrorCode::path_outside_workspace);
    CV_CHECK(normalize_relative_path("a\\b").code() == ErrorCode::invalid_argument);
    CV_CHECK(normalize_relative_path("").code() == ErrorCode::invalid_argument);
    CV_CHECK(normalize_relative_path("./").code() == ErrorCode::invalid_argument);
}

CV_TEST(resolve_in_workspace_blocks_symlink_escape) {
    auto base = fs::temp_directory_path() / ("cv_guard_" + std::to_string(std::rand()));
    fs::create_directories(base / "ws" / "sub");
    fs::create_directories(base / "outside");
    auto ok = resolve_in_workspace(base / "ws", "sub/file.txt");
    CV_REQUIRE(ok.ok());
    CV_CHECK(ok->filename() == "file.txt");

    std::error_code ec;
    fs::create_directory_symlink(base / "outside", base / "ws" / "link", ec);
    if (!ec) {
        auto bad = resolve_in_workspace(base / "ws", "link/secret.txt");
        CV_CHECK(bad.code() == ErrorCode::path_outside_workspace);
    }
    // Sibling directory sharing a name prefix must not count as inside.
    fs::create_directories(base / "ws2");
    fs::create_directory_symlink(base / "ws2", base / "ws" / "l2", ec);
    if (!ec) CV_CHECK(resolve_in_workspace(base / "ws", "l2/x").code() == ErrorCode::path_outside_workspace);
    fs::remove_all(base);
}

CV_TEST(memory_content_store_dedupes_and_verifies) {
    MemoryContentStore store;
    auto h1 = store.put(to_bytes("hello"));
    auto h2 = store.put(to_bytes("hello"));
    CV_REQUIRE(h1.ok() && h2.ok());
    CV_CHECK_EQ(*h1, *h2);
    CV_CHECK_EQ(store.size(), std::size_t{1});
    CV_CHECK_EQ(to_string(*store.get(*h1)), std::string("hello"));
    CV_CHECK(store.get(content_hash(std::string_view("missing"))).code() == ErrorCode::not_found);
}

CV_TEST(memory_workspace_fs_semantics) {
    MemoryWorkspaceFs fs;
    CV_CHECK(fs.write("docs/a.txt", to_bytes("A")).ok());
    CV_CHECK(fs.exists("docs//a.txt"));
    CV_CHECK(fs.rename("docs/a.txt", "b.txt").ok());
    CV_CHECK(!fs.exists("docs/a.txt"));
    CV_CHECK(fs.write("c.txt", to_bytes("C")).ok());
    CV_CHECK(fs.rename("c.txt", "b.txt").code() == ErrorCode::already_exists);
    CV_CHECK(fs.write("../escape", to_bytes("x")).code() == ErrorCode::path_outside_workspace);
    auto files = fs.list_files();
    CV_REQUIRE(files.ok());
    CV_CHECK_EQ(files->size(), std::size_t{2});
    CV_CHECK_EQ(files->front().path, std::string("b.txt"));
    CV_CHECK(fs.remove("nope").code() == ErrorCode::not_found);
}

CV_TEST_MAIN()
