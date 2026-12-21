#pragma once
// Private file helpers for the sync module (fsync, atomic replace, append).

#include "chronovault/error.h"

#include <cstdio>
#include <filesystem>
#include <string_view>

namespace chronovault::sync::detail {

/// Writes `data` to a temp file next to `path`, optionally fsyncs, renames over `path`.
Status write_file_atomic(const std::filesystem::path& path, std::string_view data, bool durable);
/// Best-effort fsync of a directory (no-op on Windows).
void fsync_dir(const std::filesystem::path& dir);

class AppendFile {
public:
    AppendFile() = default;
    ~AppendFile() { close(); }
    AppendFile(const AppendFile&) = delete;
    AppendFile& operator=(const AppendFile&) = delete;

    Status open(const std::filesystem::path& path);
    /// Appends and flushes; fsyncs when `sync`.
    Status append(std::string_view data, bool sync);
    void close();

private:
    std::FILE* f_ = nullptr;
};

} // namespace chronovault::sync::detail
