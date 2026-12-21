#include "chronovault/snapshot/local_fs.h"

#include "chronovault/path_guard.h"
#include "fs_util.h"

#include <algorithm>

namespace chronovault {

namespace fs = std::filesystem;

LocalWorkspaceFs::LocalWorkspaceFs(fs::path root, std::set<std::string> ignored_names)
    : root_(std::move(root)), ignored_(std::move(ignored_names)) {}

bool LocalWorkspaceFs::exists(std::string_view path) const {
    auto p = resolve_in_workspace(root_, path);
    if (!p.ok()) return false;
    std::error_code ec;
    return fs::exists(*p, ec);
}

Result<Bytes> LocalWorkspaceFs::read(std::string_view path) const {
    return read_bounded(path, UINT64_MAX);
}

Result<Bytes> LocalWorkspaceFs::read_bounded(std::string_view path, std::uint64_t max_bytes) const {
    auto p = resolve_in_workspace(root_, path);
    CV_RETURN_IF_ERROR(p);
    std::error_code ec;
    auto st = fs::status(*p, ec);
    if (ec || !fs::exists(st)) return Result<Bytes>(ErrorCode::not_found, "no such file: " + std::string(path));
    if (!fs::is_regular_file(st))
        return Result<Bytes>(ErrorCode::invalid_argument, "not a regular file: " + std::string(path));
    Bytes out;
    Status s = detail::read_whole_file(*p, out, max_bytes);
    if (!s.ok()) return s.error();
    return out;
}

Status LocalWorkspaceFs::write(std::string_view path, const Bytes& data) {
    auto p = resolve_in_workspace(root_, path);
    CV_RETURN_IF_ERROR(p);
    std::error_code ec;
    if (fs::is_directory(*p, ec))
        return Status(ErrorCode::invalid_argument, "path is a directory: " + std::string(path));
    // Temp file lives next to the target so rename stays on one filesystem.
    return detail::atomic_write_file(*p, data.data(), data.size(), p->parent_path());
}

Status LocalWorkspaceFs::remove(std::string_view path) {
    auto p = resolve_in_workspace(root_, path);
    CV_RETURN_IF_ERROR(p);
    std::error_code ec;
    auto st = fs::symlink_status(*p, ec);
    if (ec || !fs::exists(st)) return Status(ErrorCode::not_found, "no such file: " + std::string(path));
    if (fs::is_directory(st))
        return Status(ErrorCode::invalid_argument, "refusing to remove directory: " + std::string(path));
    if (!fs::remove(*p, ec) || ec)
        return Status(ErrorCode::io_error, "remove failed: " + std::string(path) + ": " + ec.message());
    return {};
}

Status LocalWorkspaceFs::rename(std::string_view from, std::string_view to) {
    auto src = resolve_in_workspace(root_, from);
    CV_RETURN_IF_ERROR(src);
    auto dst = resolve_in_workspace(root_, to);
    CV_RETURN_IF_ERROR(dst);
    std::error_code ec;
    if (!fs::exists(fs::symlink_status(*src, ec)))
        return Status(ErrorCode::not_found, "no such file: " + std::string(from));
    if (fs::exists(fs::symlink_status(*dst, ec)))
        return Status(ErrorCode::already_exists, "target exists: " + std::string(to));
    fs::create_directories(dst->parent_path(), ec);
    if (ec) return Status(ErrorCode::io_error, "cannot create directory: " + ec.message());
    fs::rename(*src, *dst, ec);
    if (ec) return Status(ErrorCode::io_error, "rename failed: " + ec.message());
    return {};
}

Result<std::vector<FileEntry>> LocalWorkspaceFs::list_files() const {
    return scan_files({});
}

Result<std::vector<FileEntry>> LocalWorkspaceFs::scan_files(const LongOpContext& ctx) const {
    return scan_files(ctx, nullptr, false);
}

Result<std::vector<FileEntry>> LocalWorkspaceFs::scan_files(const LongOpContext& ctx,
                                                           bool (*ignore)(std::string_view), bool skip_links) const {
    CV_RETURN_IF_ERROR(ctx.check_cancel());
    std::error_code ec;
    if (!fs::is_directory(root_, ec))
        return Result<std::vector<FileEntry>>(ErrorCode::not_found, "workspace root does not exist");
    fs::path canon_root = fs::weakly_canonical(root_, ec);
    std::vector<FileEntry> out;
    fs::recursive_directory_iterator it(canon_root, fs::directory_options::skip_permission_denied, ec), end;
    if (ec) return Result<std::vector<FileEntry>>(ErrorCode::io_error, "cannot list: " + ec.message());
    for (; it != end; it.increment(ec)) {
        CV_RETURN_IF_ERROR(ctx.check_cancel());
        if (ec) return Result<std::vector<FileEntry>>(ErrorCode::io_error, "cannot list: " + ec.message());
        const fs::path& p = it->path();
        std::string name = p.filename().string();
        std::error_code e2;
        auto lst = it->symlink_status(e2);
        if (e2) continue;
        bool skip_name = ignored_.count(name) > 0 || name.rfind(detail::kTempPrefix, 0) == 0;
        if (skip_name || (ignore && ignore(name))) {
            if (fs::is_directory(lst)) it.disable_recursion_pending();
            continue;
        }
        if (fs::is_directory(lst)) continue;  // real directory: recurse; symlinked dirs are not followed
        std::string rel = p.lexically_relative(canon_root).generic_string();
        auto norm = normalize_relative_path(rel);
        if (!norm.ok() || *norm != rel) continue;
        if (fs::is_symlink(lst)) {
            if (skip_links) continue;
            // Keep only symlinks to regular files that resolve inside the root.
            if (!resolve_in_workspace(canon_root, rel).ok()) continue;
            if (!fs::is_regular_file(fs::status(p, e2)) || e2) continue;
        } else if (!fs::is_regular_file(lst)) {
            continue;
        }
        auto size = fs::file_size(p, e2);
        if (e2) continue;
        out.push_back(FileEntry{rel, static_cast<std::uint64_t>(size), false});
        if (out.size() % 128 == 0) ctx.report("scan", out.size(), 0);
    }
    CV_RETURN_IF_ERROR(ctx.check_cancel());
    if (ec) return Result<std::vector<FileEntry>>(ErrorCode::io_error, "cannot list: " + ec.message());
    std::sort(out.begin(), out.end(), [](const FileEntry& a, const FileEntry& b) { return a.path < b.path; });
    return out;
}

} // namespace chronovault
