#pragma once
// Minimal pluggable logging (CV-01). The default sink discards messages; hosts
// (tests, CLI, Flutter via the C ABI) install their own sink. Thread-safe.

#include <functional>
#include <string_view>

namespace chronovault::log {

enum class Level { trace = 0, debug = 1, info = 2, warn = 3, error = 4, off = 5 };

using Sink = std::function<void(Level, std::string_view component, std::string_view message)>;

void set_sink(Sink sink);
void set_min_level(Level level);
Level min_level() noexcept;
void write(Level level, std::string_view component, std::string_view message);

inline void trace(std::string_view c, std::string_view m) { write(Level::trace, c, m); }
inline void debug(std::string_view c, std::string_view m) { write(Level::debug, c, m); }
inline void info(std::string_view c, std::string_view m) { write(Level::info, c, m); }
inline void warn(std::string_view c, std::string_view m) { write(Level::warn, c, m); }
inline void error(std::string_view c, std::string_view m) { write(Level::error, c, m); }

} // namespace chronovault::log
