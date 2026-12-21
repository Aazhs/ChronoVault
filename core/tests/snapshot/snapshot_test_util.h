#pragma once
// Shared helpers for CV-04 tests.
#include "chronovault/storage.h"

#include <atomic>
#include <chrono>
#include <cstdint>
#include <filesystem>
#include <string>

namespace sntest {

namespace fs = std::filesystem;

/// Unique temp dir, removed on destruction.
struct TempDir {
    fs::path path;
    TempDir() {
        static std::atomic<int> n{0};
        auto t = std::chrono::steady_clock::now().time_since_epoch().count();
        path = fs::temp_directory_path() /
               ("cv-snapshot-test-" + std::to_string(t) + "-" + std::to_string(n.fetch_add(1)));
        fs::create_directories(path);
    }
    ~TempDir() {
        std::error_code ec;
        fs::remove_all(path, ec);
    }
    TempDir(const TempDir&) = delete;
    TempDir& operator=(const TempDir&) = delete;
};

inline chronovault::Bytes random_bytes(std::size_t n, std::uint64_t seed) {
    chronovault::Bytes b(n);
    std::uint64_t x = seed * 0x9E3779B97F4A7C15ULL + 1;
    for (std::size_t i = 0; i < n; ++i) {
        x ^= x << 13;
        x ^= x >> 7;
        x ^= x << 17;
        b[i] = static_cast<std::uint8_t>(x >> 24);
    }
    return b;
}

} // namespace sntest
