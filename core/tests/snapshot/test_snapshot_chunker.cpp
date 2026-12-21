#include "snapshot_test_util.h"
#include "test_harness.h"

#include "chronovault/sha256.h"
#include "chronovault/snapshot/chunker.h"

#include <numeric>
#include <set>

using namespace chronovault;

namespace {
std::set<std::string> chunk_hashes(const Bytes& data, const ChunkerConfig& cfg) {
    std::set<std::string> out;
    std::size_t off = 0;
    for (auto n : chunk_sizes(data, cfg)) {
        out.insert(content_hash(std::span<const std::uint8_t>(data.data() + off, n)));
        off += n;
    }
    return out;
}
} // namespace

CV_TEST(chunker_config_validation) {
    CV_CHECK((ChunkerConfig{}).validate().ok());
    CV_CHECK(!(ChunkerConfig{0, 64, 128}).validate().ok());
    CV_CHECK(!(ChunkerConfig{100, 64, 128}).validate().ok());
    CV_CHECK(!(ChunkerConfig{16, 64, 32}).validate().ok());
    CV_CHECK((ChunkerConfig{64, 256, 1024}).validate().ok());
}

CV_TEST(chunker_small_and_empty) {
    ChunkerConfig cfg;
    CV_CHECK(chunk_sizes({}, cfg).empty());
    Bytes small = sntest::random_bytes(cfg.min_size - 1, 1);
    auto s = chunk_sizes(small, cfg);
    CV_REQUIRE(s.size() == 1);
    CV_CHECK_EQ(s[0], small.size());
    Bytes exact = sntest::random_bytes(cfg.min_size, 1);
    CV_CHECK_EQ(chunk_sizes(exact, cfg).size(), std::size_t{1});
}

CV_TEST(chunker_deterministic_and_bounded) {
    ChunkerConfig cfg;
    Bytes data = sntest::random_bytes(3u << 20, 42);
    auto a = chunk_sizes(data, cfg);
    auto b = chunk_sizes(data, cfg);
    CV_CHECK(a == b);
    CV_CHECK_EQ(std::accumulate(a.begin(), a.end(), std::size_t{0}), data.size());
    for (std::size_t i = 0; i < a.size(); ++i) {
        CV_CHECK(a[i] <= cfg.max_size);
        if (i + 1 < a.size()) CV_CHECK(a[i] >= cfg.min_size);
    }
    CV_CHECK(a.size() > 10 && a.size() < 120);  // roughly avg 64 KiB
}

CV_TEST(chunker_all_zero_hits_max) {
    ChunkerConfig cfg{64, 256, 1024};
    Bytes zeros(10000, 0);
    for (auto n : chunk_sizes(zeros, cfg)) CV_CHECK(n <= cfg.max_size);
}

CV_TEST(chunker_boundary_stability_after_insert) {
    ChunkerConfig cfg;
    Bytes base = sntest::random_bytes(2u << 20, 7);
    Bytes edited = to_bytes("0123456789");
    edited.insert(edited.end(), base.begin(), base.end());
    auto a = chunk_hashes(base, cfg);
    auto b = chunk_hashes(edited, cfg);
    std::size_t shared = 0;
    for (auto& h : a) shared += b.count(h);
    CV_CHECK(a.size() >= 15);
    // Only the first chunk(s) may change.
    CV_CHECK(shared + 3 >= a.size());
    CV_CHECK(shared * 10 >= a.size() * 8);
}

CV_TEST(chunker_boundary_stability_small_params) {
    ChunkerConfig cfg{256, 1024, 4096};
    Bytes base = sntest::random_bytes(1u << 20, 11);
    Bytes edited = base;
    edited.insert(edited.begin() + 300000, 10, 0xAB);  // mid-file insert
    auto a = chunk_hashes(base, cfg);
    auto b = chunk_hashes(edited, cfg);
    std::size_t shared = 0;
    for (auto& h : a) shared += b.count(h);
    CV_CHECK(shared * 100 >= a.size() * 97);
}

CV_TEST_MAIN()
