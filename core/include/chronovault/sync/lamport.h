#pragma once
// Lamport logical clock (thread-safe, optionally persisted to a file).

#include "chronovault/error.h"

#include <cstdint>
#include <filesystem>
#include <memory>
#include <mutex>
#include <optional>

namespace chronovault::sync {

class LamportClock {
public:
    explicit LamportClock(std::uint64_t initial = 0) : value_(initial) {}

    /// Loads the value from `file` (missing file => 0) and persists every
    /// change there (atomic temp+rename; not fsynced per tick).
    static Result<std::shared_ptr<LamportClock>> open(const std::filesystem::path& file);

    std::uint64_t value() const;
    /// Local event: value = value + 1; returns the new value.
    std::uint64_t tick();
    /// Observe a remote timestamp: value = max(value, remote) + 1; returns the new value.
    std::uint64_t observe(std::uint64_t remote);

private:
    void persist_locked();

    mutable std::mutex mu_;
    std::uint64_t value_;
    std::optional<std::filesystem::path> file_;
};

} // namespace chronovault::sync
