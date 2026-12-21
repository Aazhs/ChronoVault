#include "chronovault/graph/diff.h"

#include <algorithm>
#include <unordered_map>
#include <unordered_set>

namespace chronovault::graph {
namespace {

constexpr int kMaxEditDistance = 3000;

enum class Op : std::uint8_t { equal, del, ins };

struct Edit {
    Op op;
    std::size_t a;  // index into old lines (valid for equal/del), else position
    std::size_t b;  // index into new lines (valid for equal/ins), else position
};

// Lines keep their trailing '\n' so "x\n" != "x" (missing newline at EOF).
std::vector<std::string_view> split_lines(std::string_view text) {
    std::vector<std::string_view> out;
    std::size_t pos = 0;
    while (pos < text.size()) {
        auto nl = text.find('\n', pos);
        std::size_t end = nl == std::string_view::npos ? text.size() : nl + 1;
        out.push_back(text.substr(pos, end - pos));
        pos = end;
    }
    return out;
}

// Myers shortest edit script over the integer sequences a, b. Appends edits
// (a/b hold absolute indices = base + local). Returns false if over the cap.
bool myers(const std::vector<int>& a, const std::vector<int>& b, std::size_t base_a, std::size_t base_b,
           std::vector<Edit>& out) {
    const int n = static_cast<int>(a.size());
    const int m = static_cast<int>(b.size());
    const int max_d = std::min(n + m, kMaxEditDistance);
    const int off = max_d + 1;
    std::vector<int> v(static_cast<std::size_t>(2 * max_d + 3), 0);
    std::vector<std::vector<int>> trace;  // snapshots after each round
    int found = -1;
    for (int d = 0; d <= max_d && found < 0; ++d) {
        for (int k = -d; k <= d; k += 2) {
            int x;
            if (k == -d || (k != d && v[off + k - 1] < v[off + k + 1])) x = v[off + k + 1];
            else x = v[off + k - 1] + 1;
            int y = x - k;
            while (x < n && y < m && a[x] == b[y]) { ++x; ++y; }
            v[off + k] = x;
            if (x >= n && y >= m) { found = d; break; }
        }
        trace.emplace_back(v.begin() + (off - d - 1), v.begin() + (off + d + 2));
    }
    if (found < 0) return false;

    std::vector<Edit> rev;
    int x = n, y = m;
    for (int d = found; d > 0; --d) {
        const auto& vp = trace[static_cast<std::size_t>(d - 1)];  // covers k in [-(d), d]
        auto at = [&](int k) { return vp[static_cast<std::size_t>(k + d)]; };
        int k = x - y;
        int prev_k = (k == -d || (k != d && at(k - 1) < at(k + 1))) ? k + 1 : k - 1;
        int prev_x = at(prev_k);
        int prev_y = prev_x - prev_k;
        while (x > prev_x && y > prev_y) {
            --x; --y;
            rev.push_back({Op::equal, base_a + static_cast<std::size_t>(x), base_b + static_cast<std::size_t>(y)});
        }
        if (x == prev_x) {
            rev.push_back({Op::ins, base_a + static_cast<std::size_t>(x), base_b + static_cast<std::size_t>(prev_y)});
        } else {
            rev.push_back({Op::del, base_a + static_cast<std::size_t>(prev_x), base_b + static_cast<std::size_t>(y)});
        }
        x = prev_x; y = prev_y;
    }
    while (x > 0 && y > 0) {
        --x; --y;
        rev.push_back({Op::equal, base_a + static_cast<std::size_t>(x), base_b + static_cast<std::size_t>(y)});
    }
    out.insert(out.end(), rev.rbegin(), rev.rend());
    return true;
}

void push_line(std::vector<std::string>& lines, char prefix, std::string_view raw) {
    bool eol = !raw.empty() && raw.back() == '\n';
    std::string s(1, prefix);
    s.append(raw.substr(0, eol ? raw.size() - 1 : raw.size()));
    lines.push_back(std::move(s));
    if (!eol) lines.emplace_back("\\ No newline at end of file");
}

}  // namespace

std::vector<DiffHunk> diff_lines(std::string_view old_text, std::string_view new_text, int context) {
    if (context < 0) context = 0;
    if (old_text == new_text) return {};
    const auto ol = split_lines(old_text);
    const auto nl = split_lines(new_text);

    std::unordered_map<std::string_view, int> ids;
    auto id_of = [&](std::string_view s) { return ids.try_emplace(s, static_cast<int>(ids.size())).first->second; };
    std::vector<int> a, b;
    a.reserve(ol.size());
    b.reserve(nl.size());
    for (auto s : ol) a.push_back(id_of(s));
    for (auto s : nl) b.push_back(id_of(s));

    // Trim common prefix/suffix.
    std::size_t pre = 0;
    while (pre < a.size() && pre < b.size() && a[pre] == b[pre]) ++pre;
    std::size_t suf = 0;
    while (suf < a.size() - pre && suf < b.size() - pre && a[a.size() - 1 - suf] == b[b.size() - 1 - suf]) ++suf;

    std::vector<Edit> edits;
    edits.reserve(a.size() + b.size());
    for (std::size_t i = 0; i < pre; ++i) edits.push_back({Op::equal, i, i});
    {
        std::vector<int> ma(a.begin() + static_cast<std::ptrdiff_t>(pre), a.end() - static_cast<std::ptrdiff_t>(suf));
        std::vector<int> mb(b.begin() + static_cast<std::ptrdiff_t>(pre), b.end() - static_cast<std::ptrdiff_t>(suf));
        std::vector<Edit> mid;
        if (!myers(ma, mb, pre, pre, mid)) {
            mid.clear();
            for (std::size_t i = 0; i < ma.size(); ++i) mid.push_back({Op::del, pre + i, pre});
            for (std::size_t j = 0; j < mb.size(); ++j) mid.push_back({Op::ins, pre + ma.size(), pre + j});
        }
        // Within each change block put deletions before insertions (stable).
        for (std::size_t i = 0; i < mid.size();) {
            if (mid[i].op == Op::equal) { edits.push_back(mid[i++]); continue; }
            std::size_t j = i;
            while (j < mid.size() && mid[j].op != Op::equal) ++j;
            for (std::size_t t = i; t < j; ++t) if (mid[t].op == Op::del) edits.push_back(mid[t]);
            for (std::size_t t = i; t < j; ++t) if (mid[t].op == Op::ins) edits.push_back(mid[t]);
            i = j;
        }
    }
    for (std::size_t i = 0; i < suf; ++i) edits.push_back({Op::equal, a.size() - suf + i, b.size() - suf + i});

    // Old/new line counts consumed before each edit.
    std::vector<std::size_t> before_a(edits.size() + 1, 0), before_b(edits.size() + 1, 0);
    for (std::size_t i = 0; i < edits.size(); ++i) {
        before_a[i + 1] = before_a[i] + (edits[i].op != Op::ins ? 1 : 0);
        before_b[i + 1] = before_b[i] + (edits[i].op != Op::del ? 1 : 0);
    }

    std::vector<std::size_t> changes;
    for (std::size_t i = 0; i < edits.size(); ++i) if (edits[i].op != Op::equal) changes.push_back(i);

    std::vector<DiffHunk> hunks;
    const std::size_t ctx = static_cast<std::size_t>(context);
    for (std::size_t g = 0; g < changes.size();) {
        std::size_t first = changes[g], last = first;
        std::size_t h = g + 1;
        while (h < changes.size() && changes[h] - last - 1 <= 2 * ctx) { last = changes[h]; ++h; }
        g = h;
        std::size_t s = first >= ctx ? first - ctx : 0;
        std::size_t e = std::min(edits.size() - 1, last + ctx);
        DiffHunk hk;
        hk.old_lines = static_cast<std::int64_t>(before_a[e + 1] - before_a[s]);
        hk.new_lines = static_cast<std::int64_t>(before_b[e + 1] - before_b[s]);
        hk.old_start = static_cast<std::int64_t>(before_a[s]) + (hk.old_lines == 0 ? 0 : 1);
        hk.new_start = static_cast<std::int64_t>(before_b[s]) + (hk.new_lines == 0 ? 0 : 1);
        for (std::size_t i = s; i <= e; ++i) {
            const Edit& ed = edits[i];
            if (ed.op == Op::ins) push_line(hk.lines, '+', nl[ed.b]);
            else if (ed.op == Op::del) push_line(hk.lines, '-', ol[ed.a]);
            else push_line(hk.lines, ' ', ol[ed.a]);
        }
        hunks.push_back(std::move(hk));
    }
    return hunks;
}

bool looks_binary(std::string_view data) noexcept {
    return data.substr(0, 8192).find('\0') != std::string_view::npos;
}

std::string_view to_string(FileChangeStatus s) noexcept {
    switch (s) {
        case FileChangeStatus::added: return "added";
        case FileChangeStatus::removed: return "removed";
        case FileChangeStatus::modified: return "modified";
        case FileChangeStatus::renamed: return "renamed";
        case FileChangeStatus::unchanged: return "unchanged";
    }
    return "unchanged";
}

namespace {
std::string_view basename_of(std::string_view p) {
    auto s = p.find_last_of('/');
    return s == std::string_view::npos ? p : p.substr(s + 1);
}
}  // namespace

std::vector<FileChange> compare_file_maps(const std::map<std::string, std::string>& old_files,
                                          const std::map<std::string, std::string>& new_files) {
    std::vector<FileChange> out;
    std::map<std::string, std::vector<std::string>> removed_by_hash;  // hash -> sorted removed paths
    std::vector<std::string> added_paths;
    std::unordered_set<std::string> removed_paths;

    for (const auto& [path, hash] : old_files) {
        auto it = new_files.find(path);
        if (it == new_files.end()) {
            removed_by_hash[hash].push_back(path);
            removed_paths.insert(path);
        } else if (it->second == hash) {
            FileChange c;
            c.path = path; c.status = FileChangeStatus::unchanged; c.old_hash = hash; c.new_hash = hash;
            out.push_back(std::move(c));
        } else {
            FileChange c;
            c.path = path; c.status = FileChangeStatus::modified; c.old_hash = hash; c.new_hash = it->second;
            out.push_back(std::move(c));
        }
    }
    for (const auto& [path, hash] : new_files)
        if (!old_files.count(path)) added_paths.push_back(path);

    std::unordered_set<std::string> renamed_from;
    std::map<std::string, FileChange> added_entries;  // by path
    for (const auto& path : added_paths) {
        FileChange c;
        c.path = path;
        c.new_hash = new_files.at(path);
        c.status = FileChangeStatus::added;
        added_entries.emplace(path, std::move(c));
    }
    auto pair_up = [&](bool same_basename_only) {
        for (auto& [path, c] : added_entries) {
            if (c.status != FileChangeStatus::added) continue;
            auto it = removed_by_hash.find(*c.new_hash);
            if (it == removed_by_hash.end()) continue;
            auto& cands = it->second;
            auto pick = std::find_if(cands.begin(), cands.end(), [&](const std::string& r) {
                return !same_basename_only || basename_of(r) == basename_of(path);
            });
            if (pick == cands.end()) continue;
            c.status = FileChangeStatus::renamed;
            c.old_path = *pick;
            c.old_hash = c.new_hash;
            renamed_from.insert(*pick);
            cands.erase(pick);
        }
    };
    pair_up(true);   // same file name moved to another directory wins first
    pair_up(false);  // then any remaining identical content
    for (auto& [path, c] : added_entries) out.push_back(std::move(c));
    for (const auto& path : removed_paths) {
        if (renamed_from.count(path)) continue;
        FileChange c;
        c.path = path; c.status = FileChangeStatus::removed; c.old_hash = old_files.at(path);
        out.push_back(std::move(c));
    }
    std::sort(out.begin(), out.end(), [](const FileChange& x, const FileChange& y) {
        if (x.path != y.path) return x.path < y.path;
        return x.old_path.value_or("") < y.old_path.value_or("");
    });
    return out;
}

void fill_text_diff(FileChange& change, std::string_view old_content, std::string_view new_content, int context) {
    change.hunks.reset();
    change.is_binary = looks_binary(old_content) || looks_binary(new_content);
    if (change.is_binary || change.status == FileChangeStatus::unchanged) return;
    if (change.status == FileChangeStatus::renamed && old_content == new_content) return;
    change.hunks = diff_lines(old_content, new_content, context);
}

Json to_json(const DiffHunk& h) {
    return Json{{"old_start", h.old_start}, {"old_lines", h.old_lines}, {"new_start", h.new_start},
                {"new_lines", h.new_lines}, {"lines", h.lines}};
}

Json to_json(const FileChange& c) {
    Json j{{"path", c.path}, {"status", to_string(c.status)}, {"is_binary", c.is_binary}};
    if (c.old_path) j["old_path"] = *c.old_path;
    j["old_hash"] = c.old_hash ? Json(*c.old_hash) : Json(nullptr);
    j["new_hash"] = c.new_hash ? Json(*c.new_hash) : Json(nullptr);
    if (c.hunks) {
        Json arr = Json::array();
        for (const auto& h : *c.hunks) arr.push_back(to_json(h));
        j["hunks"] = std::move(arr);
    }
    return j;
}

}  // namespace chronovault::graph
