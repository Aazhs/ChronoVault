#pragma once
// Cooperative cancellation and progress reporting for long-running work
// (scans, hashing, restores). Shared by snapshot, graph checkout and the C ABI.

#include "chronovault/error.h"

#include <atomic>
#include <cstdint>
#include <functional>
#include <string_view>

namespace chronovault {

class CancelToken {
public:
    void cancel() noexcept { cancelled_.store(true, std::memory_order_relaxed); }
    bool is_cancelled() const noexcept { return cancelled_.load(std::memory_order_relaxed); }
    /// Convenience for loops: returns ErrorCode::cancelled once cancelled.
    Status check() const { return is_cancelled() ? Status(ErrorCode::cancelled, "operation cancelled") : Status{}; }

private:
    std::atomic<bool> cancelled_{false};
};

/// phase: short ASCII tag ("scan", "hash", "restore"); total may be 0 if unknown.
using ProgressFn = std::function<void(std::string_view phase, std::uint64_t done, std::uint64_t total)>;

/// Optional knobs passed to long operations. Both members may be null.
struct LongOpContext {
    const CancelToken* cancel = nullptr;
    ProgressFn progress;

    Status check_cancel() const { return cancel ? cancel->check() : Status{}; }
    void report(std::string_view phase, std::uint64_t done, std::uint64_t total) const {
        if (progress) progress(phase, done, total);
    }
};

} // namespace chronovault
