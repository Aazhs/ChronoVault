#pragma once
// Workspace-root path validation (CV-01, used by every filesystem adapter).
//
// Workspace-relative paths are canonical POSIX strings: no leading '/', no
// '.' or '..' segments, no empty segments, no backslashes, no NUL, no drive
// letters. This is the only form stored in operations, manifests and JSON.

#include "chronovault/error.h"

#include <filesystem>
#include <string>
#include <string_view>

namespace chronovault {

/// Validates and normalizes a workspace-relative path ("a//b/" -> "a/b").
/// Rejects absolute paths, traversal ("..") and malformed input with
/// ErrorCode::path_outside_workspace or ErrorCode::invalid_argument.
Result<std::string> normalize_relative_path(std::string_view relative);

/// Resolves `relative` under `workspace_root`, following existing symlinks,
/// and verifies the result stays inside the canonical root. The target need
/// not exist. Returns the absolute path.
Result<std::filesystem::path> resolve_in_workspace(const std::filesystem::path& workspace_root,
                                                   std::string_view relative);

} // namespace chronovault
