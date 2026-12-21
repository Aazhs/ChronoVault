#pragma once
// Deterministic text diff and file-map comparison (CV-03).
//
// The line diff is the authoritative record of a change (AI review only reads
// it). Output matches FileChange.hunks in contracts/operation.schema.json.

#include "chronovault/error.h"
#include "chronovault/model_json.h"

#include <cstdint>
#include <map>
#include <optional>
#include <string>
#include <string_view>
#include <vector>

namespace chronovault::graph {

struct DiffHunk {
    std::int64_t old_start = 0;  // 1-based; for old_lines == 0 it is the line *before* the hunk (unified-diff rule)
    std::int64_t old_lines = 0;
    std::int64_t new_start = 0;
    std::int64_t new_lines = 0;
    std::vector<std::string> lines;  // each prefixed ' ', '-' or '+'

    friend bool operator==(const DiffHunk&, const DiffHunk&) = default;
};

/// Line diff (Myers O(ND), optimal edit script) of `old_text` vs `new_text`.
///  - Lines are split on '\n'; '\r' stays part of the line.
///  - A final line without '\n' differs from the same line with it; such a line
///    is followed by a "\ No newline at end of file" marker line (git convention).
///  - Within a change block all '-' lines precede '+' lines.
///  - Identical inputs yield no hunks. `context` lines surround each change and
///    hunks whose context touches or overlaps are merged.
///  - Very dissimilar huge inputs (edit distance > 3000 after trimming common
///    prefix/suffix) fall back to "delete everything / insert everything" for
///    the differing middle: still correct and deterministic, not minimal.
std::vector<DiffHunk> diff_lines(std::string_view old_text, std::string_view new_text, int context = 3);

/// True if a NUL byte occurs in the first 8 KiB (same heuristic as git).
bool looks_binary(std::string_view data) noexcept;

enum class FileChangeStatus { added, removed, modified, renamed, unchanged };
std::string_view to_string(FileChangeStatus s) noexcept;

struct FileChange {
    std::string path;                    // new path for renames
    std::optional<std::string> old_path; // renames only
    FileChangeStatus status = FileChangeStatus::unchanged;
    std::optional<std::string> old_hash; // "sha256:<hex>"
    std::optional<std::string> new_hash;
    bool is_binary = false;
    std::optional<std::vector<DiffHunk>> hunks;  // absent for binary/unchanged

    friend bool operator==(const FileChange&, const FileChange&) = default;
};

/// Compares two path -> content-hash maps. Output is sorted by `path`.
/// A removed and an added path with the same hash become one `renamed` entry
/// (paired in sorted path order, preferring an identical basename).
std::vector<FileChange> compare_file_maps(const std::map<std::string, std::string>& old_files,
                                          const std::map<std::string, std::string>& new_files);

/// Fills is_binary/hunks of `change` from the file contents (added: old empty,
/// removed: new empty). Binary content gets no hunks. Unchanged => no hunks.
void fill_text_diff(FileChange& change, std::string_view old_content, std::string_view new_content, int context = 3);

Json to_json(const DiffHunk& h);
Json to_json(const FileChange& c);  // exactly the schema's FileChange shape

}  // namespace chronovault::graph
