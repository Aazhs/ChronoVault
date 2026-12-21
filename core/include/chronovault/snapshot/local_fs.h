#pragma once
// LocalWorkspaceFs (CV-04): IWorkspaceFs over a real directory.
//
// Every path is validated with normalize_relative_path and resolved with
// resolve_in_workspace (symlink-aware), so traversal and symlink escapes are
// rejected with path_outside_workspace. Writes are atomic (temp file in the
// target directory, fsync where available, rename over the target).

#include "chronovault/storage.h"
#include "chronovault/cancel.h"

#include <filesystem>
#include <set>
#include <string>

namespace chronovault {

class LocalWorkspaceFs final : public IWorkspaceFs {
public:
    /// Names (single path components) skipped by list_files().
    static std::set<std::string> default_ignored_names() { return {".chronovault", ".DS_Store"}; }

    explicit LocalWorkspaceFs(std::filesystem::path root,
                              std::set<std::string> ignored_names = default_ignored_names());

    const std::filesystem::path& root() const noexcept { return root_; }

    bool exists(std::string_view path) const override;
    Result<Bytes> read(std::string_view path) const override;
    Result<Bytes> read_bounded(std::string_view path, std::uint64_t max_bytes) const;
    Status write(std::string_view path, const Bytes& data) override;
    Status remove(std::string_view path) override;
    Status rename(std::string_view from, std::string_view to) override;
    /// Regular files only, sorted by path. Skips ignored names, leftover
    /// ".cvtmp-*" temp files, directory symlinks and symlinks leaving the root.
    Result<std::vector<FileEntry>> list_files() const override;
    Result<std::vector<FileEntry>> scan_files(const LongOpContext& ctx) const override;
    /// A watcher can prune temporary directories and skip all links.
    Result<std::vector<FileEntry>> scan_files(const LongOpContext& ctx,
                                              bool (*ignore)(std::string_view), bool skip_links) const;

private:
    std::filesystem::path root_;
    std::set<std::string> ignored_;
};

} // namespace chronovault
