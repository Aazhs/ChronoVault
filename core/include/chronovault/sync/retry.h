#pragma once
// Exponential backoff with full jitter (CV-05). Not thread-safe by itself:
// SyncEngine serializes access.

#include "chronovault/error.h"
#include "chronovault/sync/clock.h"

#include <cstdint>
#include <random>

namespace chronovault::sync {

struct RetryConfig {
    TimeMs base_delay_ms = 1000;
    TimeMs max_delay_ms = 60000;
    std::uint32_t max_attempts = 8;  // total attempts before the op is marked failed
    std::uint64_t seed = 0;          // 0 => nondeterministic seed
};

struct RetryDecision {
    bool retry = false;     // false => mark failed (kept in queue, never dropped)
    TimeMs delay_ms = 0;    // valid when retry
};

class RetryPolicy {
public:
    explicit RetryPolicy(RetryConfig cfg = {});

    /// Only transport_error is retryable.
    static bool is_retryable(ErrorCode code) noexcept { return code == ErrorCode::transport_error; }
    /// Upper bound of the jitter window: min(max, base * 2^(attempt-1)). attempt >= 1.
    TimeMs backoff_ceiling(std::uint32_t attempt) const noexcept;
    /// Full jitter: uniform in [0, ceiling].
    TimeMs next_delay(std::uint32_t attempt);
    /// `attempts_made` counts the attempt that just failed (>= 1).
    RetryDecision decide(std::uint32_t attempts_made, ErrorCode code);

    const RetryConfig& config() const noexcept { return cfg_; }

private:
    RetryConfig cfg_;
    std::mt19937_64 rng_;
};

} // namespace chronovault::sync
