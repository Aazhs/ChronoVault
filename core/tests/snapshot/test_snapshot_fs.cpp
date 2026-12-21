#include "snapshot_test_util.h"
#include "test_harness.h"

#include "chronovault/snapshot/local_fs.h"

#include <fstream>

using namespace chronovault;
using sntest::TempDir;
namespace fs = std::filesystem;

namespace {
std::size_t count_temp_files(const fs::path& root) {
    std::size_t n = 0;
    for (auto& e : fs::recursive_directory_iterator(root))
        if (e.path().filename().string().rfind(".cvtmp-", 0) == 0) ++n;
    return n;
}
} // namespace

CV_TEST(fs_write_read_roundtrip_and_overwrite) {
    TempDir d;
    LocalWorkspaceFs w(d.path);
    CV_CHECK(w.write("a/b/c.txt", to_bytes("hello")).ok());
    auto r = w.read("a/b/c.txt");
    CV_REQUIRE(r.ok());
    CV_CHECK_EQ(to_string(*r), std::string("hello"));
    CV_CHECK(w.write("a/b/c.txt", to_bytes("bye")).ok());
    CV_CHECK_EQ(to_string(*w.read("a/b/c.txt")), std::string("bye"));
    CV_CHECK(w.exists("a/b/c.txt"));
    CV_CHECK(!w.exists("nope"));
    CV_CHECK_EQ(w.read("nope").code(), ErrorCode::not_found);
}

CV_TEST(fs_atomic_write_leaves_no_temp_files) {
    TempDir d;
    LocalWorkspaceFs w(d.path);
    for (int i = 0; i < 20; ++i) CV_CHECK(w.write("dir/f.bin", sntest::random_bytes(1000 + i, i)).ok());
    CV_CHECK_EQ(count_temp_files(d.path), std::size_t{0});
    // Failed write (target is a directory) also leaves nothing behind.
    CV_CHECK(!w.write("dir", to_bytes("x")).ok());
    CV_CHECK_EQ(count_temp_files(d.path), std::size_t{0});
}

CV_TEST(fs_rejects_traversal_and_absolute) {
    TempDir d;
    LocalWorkspaceFs w(d.path);
    CV_CHECK_EQ(w.write("../evil.txt", to_bytes("x")).code(), ErrorCode::path_outside_workspace);
    CV_CHECK_EQ(w.write("a/../../evil.txt", to_bytes("x")).code(), ErrorCode::path_outside_workspace);
    CV_CHECK_EQ(w.write("/etc/evil", to_bytes("x")).code(), ErrorCode::path_outside_workspace);
    CV_CHECK_EQ(w.read("../x").code(), ErrorCode::path_outside_workspace);
    CV_CHECK_EQ(w.remove("../x").code(), ErrorCode::path_outside_workspace);
    CV_CHECK(!w.exists("../x"));
    CV_CHECK(!fs::exists(d.path.parent_path() / "evil.txt"));
}

CV_TEST(fs_rejects_symlink_escape) {
    TempDir d, outside;
    fs::path root = d.path / "ws";
    fs::create_directories(root);
    {
        std::ofstream(outside.path / "secret.txt") << "secret";
    }
    std::error_code ec;
    fs::create_directory_symlink(outside.path, root / "link", ec);
    if (ec) return;  // platform without symlink privilege
    fs::create_symlink(outside.path / "secret.txt", root / "file_link", ec);
    LocalWorkspaceFs w(root);
    CV_CHECK_EQ(w.read("link/secret.txt").code(), ErrorCode::path_outside_workspace);
    CV_CHECK_EQ(w.write("link/new.txt", to_bytes("x")).code(), ErrorCode::path_outside_workspace);
    CV_CHECK_EQ(w.read("file_link").code(), ErrorCode::path_outside_workspace);
    CV_CHECK_EQ(w.remove("link/secret.txt").code(), ErrorCode::path_outside_workspace);
    CV_CHECK(fs::exists(outside.path / "secret.txt"));
    CV_CHECK(!fs::exists(outside.path / "new.txt"));
    CV_CHECK(w.write("ok.txt", to_bytes("1")).ok());
    // Escaping symlinks are not listed.
    auto l = w.list_files();
    CV_REQUIRE(l.ok());
    CV_CHECK_EQ(l->size(), std::size_t{1});
    CV_CHECK_EQ((*l)[0].path, std::string("ok.txt"));
}

CV_TEST(fs_internal_file_symlink_is_listed) {
    TempDir d;
    LocalWorkspaceFs w(d.path);
    CV_CHECK(w.write("real.txt", to_bytes("abc")).ok());
    std::error_code ec;
    fs::create_symlink(d.path / "real.txt", d.path / "alias.txt", ec);
    if (ec) return;
    auto l = w.list_files();
    CV_REQUIRE(l.ok());
    CV_CHECK_EQ(l->size(), std::size_t{2});
}

CV_TEST(fs_rename_semantics) {
    TempDir d;
    LocalWorkspaceFs w(d.path);
    CV_CHECK(w.write("a.txt", to_bytes("A")).ok());
    CV_CHECK(w.write("b.txt", to_bytes("B")).ok());
    CV_CHECK_EQ(w.rename("a.txt", "b.txt").code(), ErrorCode::already_exists);
    CV_CHECK_EQ(to_string(*w.read("b.txt")), std::string("B"));
    CV_CHECK_EQ(w.rename("missing", "z").code(), ErrorCode::not_found);
    CV_CHECK(w.rename("a.txt", "deep/er/c.txt").ok());
    CV_CHECK(!w.exists("a.txt"));
    CV_CHECK_EQ(to_string(*w.read("deep/er/c.txt")), std::string("A"));
    CV_CHECK_EQ(w.rename("b.txt", "../x").code(), ErrorCode::path_outside_workspace);
}

CV_TEST(fs_remove) {
    TempDir d;
    LocalWorkspaceFs w(d.path);
    CV_CHECK(w.write("x/y.txt", to_bytes("1")).ok());
    CV_CHECK(w.remove("x/y.txt").ok());
    CV_CHECK_EQ(w.remove("x/y.txt").code(), ErrorCode::not_found);
    CV_CHECK_EQ(w.remove("x").code(), ErrorCode::invalid_argument);  // never removes directories
}

CV_TEST(fs_list_sorted_recursive_with_ignores) {
    TempDir d;
    LocalWorkspaceFs w(d.path);
    CV_CHECK(w.write("z.txt", to_bytes("z")).ok());
    CV_CHECK(w.write("a/b.txt", to_bytes("bb")).ok());
    CV_CHECK(w.write("a/a.txt", to_bytes("a")).ok());
    CV_CHECK(w.write(".chronovault/state.db", to_bytes("s")).ok());
    CV_CHECK(w.write("sub/.DS_Store", to_bytes("s")).ok());
    { std::ofstream(d.path / "a" / ".cvtmp-leftover") << "junk"; }
    auto l = w.list_files();
    CV_REQUIRE(l.ok());
    CV_REQUIRE(l->size() == 3);
    CV_CHECK_EQ((*l)[0].path, std::string("a/a.txt"));
    CV_CHECK_EQ((*l)[1].path, std::string("a/b.txt"));
    CV_CHECK_EQ((*l)[1].size, std::uint64_t{2});
    CV_CHECK_EQ((*l)[2].path, std::string("z.txt"));

    LocalWorkspaceFs w2(d.path, {});  // nothing ignored except temp files
    CV_CHECK_EQ(w2.list_files()->size(), std::size_t{5});
}

CV_TEST(fs_large_file_roundtrip) {
    TempDir d;
    LocalWorkspaceFs w(d.path);
    Bytes big = sntest::random_bytes(24u << 20, 3);
    CV_CHECK(w.write("big.bin", big).ok());
    auto r = w.read("big.bin");
    CV_REQUIRE(r.ok());
    CV_CHECK(*r == big);
}

CV_TEST_MAIN()
