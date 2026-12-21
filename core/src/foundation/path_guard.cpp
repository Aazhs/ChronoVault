#include "chronovault/path_guard.h"

#include <vector>

namespace chronovault {

namespace fs = std::filesystem;

Result<std::string> normalize_relative_path(std::string_view rel) {
    if (rel.empty()) return Result<std::string>(ErrorCode::invalid_argument, "empty path");
    if (rel.find('\0') != std::string_view::npos)
        return Result<std::string>(ErrorCode::invalid_argument, "path contains NUL");
    if (rel.find('\\') != std::string_view::npos)
        return Result<std::string>(ErrorCode::invalid_argument, "path must use '/' separators");
    if (rel.front() == '/')
        return Result<std::string>(ErrorCode::path_outside_workspace, "absolute path not allowed");
    if (rel.size() >= 2 && rel[1] == ':')
        return Result<std::string>(ErrorCode::path_outside_workspace, "drive-qualified path not allowed");

    std::vector<std::string_view> parts;
    std::size_t start = 0;
    while (start <= rel.size()) {
        std::size_t end = rel.find('/', start);
        if (end == std::string_view::npos) end = rel.size();
        auto seg = rel.substr(start, end - start);
        if (seg == "..")
            return Result<std::string>(ErrorCode::path_outside_workspace, "path traversal not allowed");
        if (!seg.empty() && seg != ".") parts.push_back(seg);
        start = end + 1;
    }
    if (parts.empty()) return Result<std::string>(ErrorCode::invalid_argument, "path has no components");

    std::string out;
    for (std::size_t i = 0; i < parts.size(); ++i) {
        if (i) out.push_back('/');
        out.append(parts[i]);
    }
    return out;
}

Result<fs::path> resolve_in_workspace(const fs::path& workspace_root, std::string_view relative) {
    auto norm = normalize_relative_path(relative);
    CV_RETURN_IF_ERROR(norm);

    std::error_code ec;
    fs::path root = fs::weakly_canonical(workspace_root, ec);
    if (ec) return Result<fs::path>(ErrorCode::io_error, "cannot resolve workspace root: " + ec.message());

    fs::path candidate = fs::weakly_canonical(root / fs::path(*norm), ec);
    if (ec) return Result<fs::path>(ErrorCode::io_error, "cannot resolve path: " + ec.message());

    // Component-wise prefix check (string prefix would accept "/root2").
    auto r = root.begin();
    auto c = candidate.begin();
    for (; r != root.end(); ++r, ++c) {
        if (r->empty()) continue;  // trailing separator component
        if (c == candidate.end() || *r != *c)
            return Result<fs::path>(ErrorCode::path_outside_workspace, "path escapes workspace root");
    }
    if (c == candidate.end())
        return Result<fs::path>(ErrorCode::path_outside_workspace, "path resolves to workspace root");
    return candidate;
}

} // namespace chronovault
