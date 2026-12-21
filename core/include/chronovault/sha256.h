#pragma once
// Portable SHA-256 (FIPS 180-4), no platform crypto dependency (CV-01).
// Content hashes are written as "sha256:<64 lowercase hex>" everywhere.

#include <array>
#include <cstddef>
#include <cstdint>
#include <span>
#include <string>
#include <string_view>

namespace chronovault {

class Sha256 {
public:
    using Digest = std::array<std::uint8_t, 32>;

    Sha256();
    void update(std::span<const std::uint8_t> data);
    void update(std::string_view data);
    Digest finish();  // object must not be reused afterwards

    static Digest digest(std::span<const std::uint8_t> data);
    static std::string hex(const Digest& d);

private:
    void transform(const std::uint8_t* block);
    std::array<std::uint32_t, 8> state_;
    std::array<std::uint8_t, 64> buffer_{};
    std::uint64_t bit_len_ = 0;
    std::size_t buffer_len_ = 0;
};

/// "sha256:<hex>" for the given bytes.
std::string content_hash(std::span<const std::uint8_t> data);
std::string content_hash(std::string_view data);
/// True if `h` is "sha256:" followed by 64 lowercase hex digits.
bool is_valid_content_hash(std::string_view h);

} // namespace chronovault
