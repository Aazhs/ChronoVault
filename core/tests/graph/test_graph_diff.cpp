#include "chronovault/graph/diff.h"
#include "test_harness.h"

using namespace chronovault;
using namespace chronovault::graph;
using Lines = std::vector<std::string>;

CV_TEST(identical_has_no_hunks) {
    CV_CHECK(diff_lines("", "").empty());
    CV_CHECK(diff_lines("a\nb\n", "a\nb\n").empty());
}

CV_TEST(empty_to_text) {
    auto h = diff_lines("", "a\nb\n");
    CV_REQUIRE(h.size() == 1);
    CV_CHECK_EQ(h[0].old_start, std::int64_t{0});
    CV_CHECK_EQ(h[0].old_lines, std::int64_t{0});
    CV_CHECK_EQ(h[0].new_start, std::int64_t{1});
    CV_CHECK_EQ(h[0].new_lines, std::int64_t{2});
    CV_CHECK(h[0].lines == (Lines{"+a", "+b"}));
}

CV_TEST(text_to_empty) {
    auto h = diff_lines("a\nb\n", "");
    CV_REQUIRE(h.size() == 1);
    CV_CHECK_EQ(h[0].old_start, std::int64_t{1});
    CV_CHECK_EQ(h[0].old_lines, std::int64_t{2});
    CV_CHECK_EQ(h[0].new_start, std::int64_t{0});
    CV_CHECK_EQ(h[0].new_lines, std::int64_t{0});
    CV_CHECK(h[0].lines == (Lines{"-a", "-b"}));
}

CV_TEST(middle_insertion_with_context) {
    auto h = diff_lines("1\n2\n3\n4\n5\n6\n7\n8\n9\n", "1\n2\n3\n4\nX\n5\n6\n7\n8\n9\n", 3);
    CV_REQUIRE(h.size() == 1);
    CV_CHECK_EQ(h[0].old_start, std::int64_t{2});
    CV_CHECK_EQ(h[0].old_lines, std::int64_t{6});
    CV_CHECK_EQ(h[0].new_start, std::int64_t{2});
    CV_CHECK_EQ(h[0].new_lines, std::int64_t{7});
    CV_CHECK(h[0].lines == (Lines{" 2", " 3", " 4", "+X", " 5", " 6", " 7"}));
}

CV_TEST(replacement_orders_deletes_first) {
    auto h = diff_lines("a\nb\nc\n", "a\nB\nC\nc2\n", 1);
    CV_REQUIRE(h.size() == 1);
    CV_CHECK(h[0].lines == (Lines{" a", "-b", "-c", "+B", "+C", "+c2"}));
    CV_CHECK_EQ(h[0].old_lines, std::int64_t{3});
    CV_CHECK_EQ(h[0].new_lines, std::int64_t{4});
}

static std::string numbered(int n, int replace_a = -1, int replace_b = -1) {
    std::string s;
    for (int i = 1; i <= n; ++i) {
        s += (i == replace_a || i == replace_b) ? "CHANGED" + std::to_string(i) : "line" + std::to_string(i);
        s += '\n';
    }
    return s;
}

CV_TEST(multiple_hunks_and_context_merging) {
    // Changes at 3 and 20 are far apart => two hunks with 3 lines of context.
    auto far = diff_lines(numbered(30), numbered(30, 3, 20), 3);
    CV_REQUIRE(far.size() == 2);
    CV_CHECK_EQ(far[0].old_start, std::int64_t{1});
    CV_CHECK_EQ(far[0].old_lines, std::int64_t{6});  // lines 1..6 (only 2 lines of leading context exist)
    CV_CHECK_EQ(far[1].old_start, std::int64_t{17});
    CV_CHECK_EQ(far[1].old_lines, std::int64_t{7});  // 17..23
    // Changes at 3 and 9: 5 unchanged lines between (<= 2*context) => merged.
    auto merged = diff_lines(numbered(30), numbered(30, 3, 9), 3);
    CV_CHECK_EQ(merged.size(), std::size_t{1});
    // Exactly 2*context+1 apart => separate.
    auto split = diff_lines(numbered(30), numbered(30, 3, 11), 3);
    CV_CHECK_EQ(split.size(), std::size_t{2});
    // Zero context.
    auto zero = diff_lines(numbered(10), numbered(10, 2, 9), 0);
    CV_REQUIRE(zero.size() == 2);
    CV_CHECK(zero[0].lines == (Lines{"-line2", "+CHANGED2"}));
    CV_CHECK_EQ(zero[1].old_start, std::int64_t{9});
}

CV_TEST(hunk_headers_are_consistent_and_apply) {
    std::string a = numbered(40), b = numbered(37, 5, 30) + "tail\n";
    auto hunks = diff_lines(a, b, 3);
    // Re-apply hunks to `a` and compare with `b`.
    std::vector<std::string> old_lines, out;
    for (std::size_t p = 0; p < a.size();) { auto e = a.find('\n', p); old_lines.push_back(a.substr(p, e - p)); p = e + 1; }
    std::size_t cursor = 0;
    for (const auto& h : hunks) {
        std::size_t start = h.old_lines == 0 ? std::size_t(h.old_start) : std::size_t(h.old_start - 1);
        while (cursor < start) out.push_back(old_lines[cursor++]);
        std::int64_t o = 0, n = 0;
        for (const auto& l : h.lines) {
            if (l[0] == ' ') { out.push_back(old_lines[cursor++]); ++o; ++n; }
            else if (l[0] == '-') { CV_CHECK_EQ(l.substr(1), old_lines[cursor]); ++cursor; ++o; }
            else if (l[0] == '+') { out.push_back(l.substr(1)); ++n; }
        }
        CV_CHECK_EQ(o, h.old_lines);
        CV_CHECK_EQ(n, h.new_lines);
    }
    while (cursor < old_lines.size()) out.push_back(old_lines[cursor++]);
    std::string rebuilt;
    for (auto& l : out) rebuilt += l + "\n";
    CV_CHECK_EQ(rebuilt, b);
}

CV_TEST(no_newline_at_eof_is_visible) {
    auto h = diff_lines("a\nb", "a\nb\n", 3);
    CV_REQUIRE(h.size() == 1);
    CV_CHECK(h[0].lines == (Lines{" a", "-b", "\\ No newline at end of file", "+b"}));
}

CV_TEST(deterministic) {
    std::string a = numbered(200, 7, 150), b = numbered(210, 90, 100);
    CV_CHECK(diff_lines(a, b) == diff_lines(a, b));
}

CV_TEST(binary_detection) {
    CV_CHECK(!looks_binary("plain text\n"));
    CV_CHECK(looks_binary(std::string("ab\0cd", 5)));
    std::string late(9000, 'a');
    late[8500] = '\0';
    CV_CHECK(!looks_binary(late));  // NUL beyond the first 8 KiB
}

CV_TEST(compare_file_maps_basic) {
    std::map<std::string, std::string> a{{"keep.txt", "h1"}, {"mod.txt", "h2"}, {"gone.txt", "h3"}};
    std::map<std::string, std::string> b{{"keep.txt", "h1"}, {"mod.txt", "h2b"}, {"new.txt", "h4"}};
    auto c = compare_file_maps(a, b);
    CV_REQUIRE(c.size() == 4);
    CV_CHECK_EQ(c[0].path, std::string("gone.txt"));
    CV_CHECK(c[0].status == FileChangeStatus::removed);
    CV_CHECK(!c[0].new_hash);
    CV_CHECK(c[1].status == FileChangeStatus::unchanged);
    CV_CHECK(c[2].status == FileChangeStatus::modified);
    CV_CHECK_EQ(*c[2].old_hash, std::string("h2"));
    CV_CHECK_EQ(*c[2].new_hash, std::string("h2b"));
    CV_CHECK(c[3].status == FileChangeStatus::added);
    CV_CHECK(!c[3].old_hash);
}

CV_TEST(compare_file_maps_rename_detection) {
    std::map<std::string, std::string> a{{"docs/old.txt", "H"}, {"b.txt", "X"}, {"z/dup.txt", "D"}};
    std::map<std::string, std::string> b{{"docs/new.txt", "H"}, {"b.txt", "X"}, {"y/dup.txt", "D"}, {"extra.txt", "D"}};
    auto c = compare_file_maps(a, b);
    // extra.txt, b.txt, docs/new.txt, y/dup.txt (sorted by new path)
    CV_REQUIRE(c.size() == 4);
    CV_CHECK_EQ(c[0].path, std::string("b.txt"));
    CV_CHECK(c[0].status == FileChangeStatus::unchanged);
    CV_CHECK_EQ(c[1].path, std::string("docs/new.txt"));
    CV_CHECK(c[1].status == FileChangeStatus::renamed);
    CV_CHECK_EQ(*c[1].old_path, std::string("docs/old.txt"));
    // Two added files share one removed hash: basename match wins; the other is added.
    CV_CHECK_EQ(c[2].path, std::string("extra.txt"));
    CV_CHECK(c[2].status == FileChangeStatus::added);
    CV_CHECK_EQ(c[3].path, std::string("y/dup.txt"));
    CV_CHECK(c[3].status == FileChangeStatus::renamed);
    CV_CHECK_EQ(*c[3].old_path, std::string("z/dup.txt"));
    CV_CHECK(compare_file_maps({}, {}).empty());
}

CV_TEST(file_change_json_shape) {
    FileChange c;
    c.path = "a.txt";
    c.status = FileChangeStatus::modified;
    c.old_hash = "sha256:" + std::string(64, 'a');
    c.new_hash = "sha256:" + std::string(64, 'b');
    fill_text_diff(c, "x\n", "y\n");
    Json j = to_json(c);
    CV_CHECK_EQ(j["status"].get<std::string>(), std::string("modified"));
    CV_CHECK(j["is_binary"] == false);
    CV_REQUIRE(j.contains("hunks") && j["hunks"].size() == 1);
    CV_CHECK_EQ(j["hunks"][0]["lines"][0].get<std::string>(), std::string("-x"));
    CV_CHECK(!j.contains("old_path"));

    FileChange bin;
    bin.path = "b.bin";
    bin.status = FileChangeStatus::modified;
    fill_text_diff(bin, std::string("\0a", 2), "text");
    Json jb = to_json(bin);
    CV_CHECK(jb["is_binary"] == true);
    CV_CHECK(!jb.contains("hunks"));
    CV_CHECK(jb["old_hash"].is_null());

    FileChange same;
    same.path = "s";
    same.status = FileChangeStatus::unchanged;
    fill_text_diff(same, "a", "a");
    CV_CHECK(!to_json(same).contains("hunks"));
}

CV_TEST(very_different_large_inputs_fall_back) {
    std::string a, b;
    for (int i = 0; i < 4000; ++i) { a += "a" + std::to_string(i) + "\n"; b += "b" + std::to_string(i) + "\n"; }
    auto h = diff_lines(a, b, 3);
    CV_REQUIRE(h.size() == 1);
    CV_CHECK_EQ(h[0].old_lines, std::int64_t{4000});
    CV_CHECK_EQ(h[0].new_lines, std::int64_t{4000});
}

CV_TEST_MAIN()
