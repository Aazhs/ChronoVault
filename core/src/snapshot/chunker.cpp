#include "chronovault/snapshot/chunker.h"

#include <algorithm>
#include <array>

namespace chronovault {

namespace {

const std::array<std::uint64_t, 256>& gear_table() {
    static const std::array<std::uint64_t, 256> table = [] {
        std::array<std::uint64_t, 256> t{};
        std::uint64_t x = 0x9E3779B97F4A7C15ULL;  // splitmix64, fixed seed => stable chunk boundaries forever
        for (auto& v : t) {
            x += 0x9E3779B97F4A7C15ULL;
            std::uint64_t z = x;
            z = (z ^ (z >> 30)) * 0xBF58476D1CE4E5B9ULL;
            z = (z ^ (z >> 27)) * 0x94D049BB133111EBULL;
            v = z ^ (z >> 31);
        }
        return t;
    }();
    return table;
}

unsigned floor_log2(std::size_t v) {
    unsigned b = 0;
    while (v >>= 1) ++b;
    return b;
}

std::uint64_t top_mask(unsigned bits) { return bits >= 64 ? ~0ULL : (((1ULL << bits) - 1) << (64 - bits)); }

std::size_t next_cut(const std::uint8_t* p, std::size_t n, const ChunkerConfig& c, std::uint64_t mask_s,
                     std::uint64_t mask_l) {
    if (n <= c.min_size) return n;
    const auto& gear = gear_table();
    std::size_t limit = std::min(n, c.max_size);
    std::size_t normal = std::min(c.avg_size, limit);
    std::uint64_t h = 0;
    std::size_t i = c.min_size;
    for (; i < normal; ++i) {
        h = (h << 1) + gear[p[i]];
        if ((h & mask_s) == 0) return i + 1;
    }
    for (; i < limit; ++i) {
        h = (h << 1) + gear[p[i]];
        if ((h & mask_l) == 0) return i + 1;
    }
    return limit;
}

} // namespace

Status ChunkerConfig::validate() const {
    if (min_size == 0 || avg_size < 16 || !(min_size <= avg_size && avg_size <= max_size))
        return Status(ErrorCode::invalid_argument, "chunker requires 0 < min <= avg <= max and avg >= 16");
    if (avg_size > (std::size_t{1} << 40)) return Status(ErrorCode::invalid_argument, "avg_size too large");
    return {};
}

std::vector<std::size_t> chunk_sizes(std::span<const std::uint8_t> data, const ChunkerConfig& cfg) {
    std::vector<std::size_t> out;
    unsigned bits = floor_log2(cfg.avg_size);
    std::uint64_t ms = top_mask(bits + 2), ml = top_mask(bits - 2);
    std::size_t pos = 0;
    while (pos < data.size()) {
        std::size_t len = next_cut(data.data() + pos, data.size() - pos, cfg, ms, ml);
        out.push_back(len);
        pos += len;
    }
    return out;
}

} // namespace chronovault
