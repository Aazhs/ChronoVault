#pragma once
// Internal helpers for the snapshot module (not installed API).
#include "chronovault/error.h"

#include <cstddef>
#include <cstdint>
#include <filesystem>
#include <string_view>
#include <vector>

namespace chronovault::detail {

inline constexpr std::string_view kTempPrefix = ".cvtmp-";

/// Writes `n` bytes to a unique temp file inside `tmp_dir` (created if needed),
/// flushes + fsyncs, then renames it over `target` and fsyncs the parent dir
/// (POSIX). The temp file is removed on failure. `tmp_dir` must be on the same
/// filesystem as `target`. Parent of `target` is created.
Status atomic_write_file(const std::filesystem::path& target, const std::uint8_t* data, std::size_t n,
                         const std::filesystem::path& tmp_dir);

/// Reads a whole regular file.
Status read_whole_file(const std::filesystem::path& p, std::vector<std::uint8_t>& out,
                       std::uint64_t max_bytes = UINT64_MAX);

} // namespace chronovault::detail
