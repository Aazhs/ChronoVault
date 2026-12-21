#include "chronovault/sync/retry.h"

#include <algorithm>

namespace chronovault::sync {

RetryPolicy::RetryPolicy(RetryConfig cfg)
    : cfg_(cfg), rng_(cfg.seed != 0 ? cfg.seed : std::random_device{}()) {}

TimeMs RetryPolicy::backoff_ceiling(std::uint32_t attempt) const noexcept {
    if (attempt == 0) attempt = 1;
    TimeMs ceiling = cfg_.base_delay_ms;
    for (std::uint32_t i = 1; i < attempt && ceiling < cfg_.max_delay_ms; ++i) ceiling *= 2;
    return std::min(ceiling, cfg_.max_delay_ms);
}

TimeMs RetryPolicy::next_delay(std::uint32_t attempt) {
    TimeMs ceiling = backoff_ceiling(attempt);
    if (ceiling <= 0) return 0;
    return std::uniform_int_distribution<TimeMs>(0, ceiling)(rng_);
}

RetryDecision RetryPolicy::decide(std::uint32_t attempts_made, ErrorCode code) {
    if (!is_retryable(code) || attempts_made >= cfg_.max_attempts) return {false, 0};
    return {true, next_delay(attempts_made)};
}

} // namespace chronovault::sync
