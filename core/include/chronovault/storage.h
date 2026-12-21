#pragma once
// Storage interfaces shared by all core modules (CV-01 contract).
//
//  - IContentStore: content-addressed blob store keyed by "sha256:<hex>".
//    CV-04 provides the durable, chunked, deduplicated implementation.
//  - IWorkspaceFs: mutation/read adapter over the user's workspace using
//    canonical workspace-relative paths (see path_guard.h). CV-04 provides
//    the real local filesystem implementation; domain code (ops, graph,
//    sync) depends only on this interface.
//
// In-memory implementations are provided here for tests and fakes.

#include "chronovault/cancel.h"
#include "chronovault/error.h"

#include <cstdint>
#include <map>
#include <memory>
#include <mutex>
#include <string>
#include <string_view>
#include <unordered_map>
#include <vector>

namespace chronovault {

using Bytes = std::vector<std::uint8_t>;

inline Bytes to_bytes(std::string_view s) { return Bytes(s.begin(), s.end()); }
inline std::string to_string(const Bytes& b) { return std::string(b.begin(), b.end()); }

class IContentStore {
public:
    virtual ~IContentStore() = default;
    /// Stores bytes and returns their content hash. Idempotent (deduplicating).
    virtual Result<std::string> put(const Bytes& data) = 0;
    /// Like put, also returns whether a new blob was written. Implementations
    /// can override to reuse the computed hash and report insertion atomically.
    virtual Result<std::string> put_counted(const Bytes& data, bool& inserted);
    /// Returns the bytes for `hash`; verifies integrity (integrity_failure on mismatch).
    virtual Result<Bytes> get(std::string_view hash) const = 0;
    virtual bool contains(std::string_view hash) const = 0;
};

struct FileEntry {
    std::string path;        // canonical workspace-relative path
    std::uint64_t size = 0;
    bool is_directory = false;
};

class IWorkspaceFs {
public:
    virtual ~IWorkspaceFs() = default;
    virtual bool exists(std::string_view path) const = 0;
    virtual Result<Bytes> read(std::string_view path) const = 0;
    /// Atomic replace-or-create (write temp + rename). Creates parent dirs.
    virtual Status write(std::string_view path, const Bytes& data) = 0;
    virtual Status remove(std::string_view path) = 0;
    /// Fails with already_exists if `to` exists. Creates parent dirs of `to`.
    virtual Status rename(std::string_view from, std::string_view to) = 0;
    /// Recursively lists regular files (not directories), sorted by path.
    virtual Result<std::vector<FileEntry>> list_files() const = 0;
    /// Long-running adapters may also honour cancellation during enumeration.
    virtual Result<std::vector<FileEntry>> scan_files(const LongOpContext& ctx) const {
        CV_RETURN_IF_ERROR(ctx.check_cancel());
        return list_files();
    }
};

/// Thread-safe in-memory content store (tests, fakes).
class MemoryContentStore final : public IContentStore {
public:
    Result<std::string> put(const Bytes& data) override;
    Result<std::string> put_counted(const Bytes& data, bool& inserted) override;
    Result<Bytes> get(std::string_view hash) const override;
    bool contains(std::string_view hash) const override;
    std::size_t size() const;

private:
    mutable std::mutex mu_;
    std::unordered_map<std::string, Bytes> blobs_;
};

/// In-memory workspace (tests, fakes). Validates paths like the real adapter.
class MemoryWorkspaceFs final : public IWorkspaceFs {
public:
    bool exists(std::string_view path) const override;
    Result<Bytes> read(std::string_view path) const override;
    Status write(std::string_view path, const Bytes& data) override;
    Status remove(std::string_view path) override;
    Status rename(std::string_view from, std::string_view to) override;
    Result<std::vector<FileEntry>> list_files() const override;

private:
    mutable std::mutex mu_;
    std::map<std::string, Bytes> files_;
};

} // namespace chronovault
