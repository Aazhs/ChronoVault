#include "chronovault/log.h"

#include <atomic>
#include <mutex>

namespace chronovault::log {

namespace {
std::mutex g_mutex;
Sink g_sink;  // empty = discard
std::atomic<Level> g_min_level{Level::info};
} // namespace

void set_sink(Sink sink) {
    std::lock_guard lock(g_mutex);
    g_sink = std::move(sink);
}

void set_min_level(Level level) { g_min_level.store(level); }
Level min_level() noexcept { return g_min_level.load(); }

void write(Level level, std::string_view component, std::string_view message) {
    if (level < g_min_level.load() || level == Level::off) return;
    std::lock_guard lock(g_mutex);
    if (g_sink) g_sink(level, component, message);
}

} // namespace chronovault::log
