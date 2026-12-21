#pragma once
// Injectable wall clock for the sync engine (retry schedule, next_attempt_at).

#include "chronovault/error.h"

#include <atomic>
#include <cstdint>
#include <string>
#include <string_view>

namespace chronovault::sync {

/// Milliseconds since the Unix epoch (UTC).
using TimeMs = std::int64_t;

class IClock {
public:
    virtual ~IClock() = default;
    virtual TimeMs now() const = 0;
};

class SystemClock final : public IClock {
public:
    TimeMs now() const override;
};

/// Deterministic clock for tests. Thread-safe.
class ManualClock final : public IClock {
public:
    explicit ManualClock(TimeMs start = 0) : now_(start) {}
    TimeMs now() const override { return now_.load(); }
    void set(TimeMs t) { now_.store(t); }
    void advance(TimeMs delta) { now_.fetch_add(delta); }

private:
    std::atomic<TimeMs> now_;
};

/// RFC 3339 UTC with millisecond precision ("2026-01-02T03:04:05.678Z").
std::string format_time_rfc3339(TimeMs t);
Result<TimeMs> parse_time_rfc3339(std::string_view text);

} // namespace chronovault::sync
