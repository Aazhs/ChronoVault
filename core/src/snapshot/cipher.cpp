#include "chronovault/snapshot/cipher.h"

#include "chronovault/sha256.h"

#include <algorithm>

namespace chronovault {

namespace {
constexpr std::uint8_t kMagic[4] = {'X', 'T', 'C', '1'};
}

XorTestCipher::XorTestCipher(std::string key) : key_(std::move(key)) {
    if (key_.empty()) key_ = "\x01";
    auto d = Sha256::digest({reinterpret_cast<const std::uint8_t*>(key_.data()), key_.size()});
    for (std::size_t i = 0; i < 4; ++i) check_[i] = d[i];
}

std::string XorTestCipher::key_id() const { return "xor-test:" + Sha256::hex(Sha256::digest({check_.data(), 4})).substr(0, 8); }

Result<Bytes> XorTestCipher::encrypt(const Bytes& plain) const {
    Bytes out;
    out.reserve(8 + plain.size());
    out.insert(out.end(), kMagic, kMagic + 4);
    out.insert(out.end(), check_.begin(), check_.end());
    for (std::size_t i = 0; i < plain.size(); ++i)
        out.push_back(static_cast<std::uint8_t>(plain[i] ^ static_cast<std::uint8_t>(key_[i % key_.size()]) ^
                                                 static_cast<std::uint8_t>(i * 31 + 7)));
    return out;
}

Result<Bytes> XorTestCipher::decrypt(const Bytes& c) const {
    if (c.size() < 8 || !std::equal(kMagic, kMagic + 4, c.begin()))
        return Result<Bytes>(ErrorCode::crypto_error, "not an XorTestCipher blob");
    if (!std::equal(check_.begin(), check_.end(), c.begin() + 4))
        return Result<Bytes>(ErrorCode::crypto_error, "wrong key");
    Bytes out(c.size() - 8);
    for (std::size_t i = 0; i < out.size(); ++i)
        out[i] = static_cast<std::uint8_t>(c[8 + i] ^ static_cast<std::uint8_t>(key_[i % key_.size()]) ^
                                           static_cast<std::uint8_t>(i * 31 + 7));
    return out;
}

} // namespace chronovault
