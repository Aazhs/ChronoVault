#pragma once
// Content-defined chunking (CV-04): FastCDC-style gear rolling hash with
// normalized chunking (stricter mask before the average size, looser after).

#include "chronovault/error.h"

#include <cstddef>
#include <cstdint>
#include <span>
#include <vector>

namespace chronovault {

struct ChunkerConfig {
    std::size_t min_size = 16 * 1024;
    std::size_t avg_size = 64 * 1024;   // should be a power of two (rounded down otherwise)
    std::size_t max_size = 256 * 1024;

    Status validate() const;
};

/// Splits `data` into chunk sizes (sum == data.size(); empty input -> empty).
/// Deterministic. Every chunk is in [min,max] except possibly the last, which
/// may be shorter than min. Config must be valid.
std::vector<std::size_t> chunk_sizes(std::span<const std::uint8_t> data, const ChunkerConfig& cfg);

} // namespace chronovault
