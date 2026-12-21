#include "chronovault/snapshot/cipher.h"

#include "chronovault/sha256.h"
#include "chronovault/uuid.h"

#include <monocypher-ed25519.h>
#include <monocypher.h>

#include <algorithm>

#if defined(_WIN32)
#include <windows.h>
#include <bcrypt.h>
#elif defined(__APPLE__)
#include <Security/SecRandom.h>
#else
#include <cerrno>
#include <fcntl.h>
#include <unistd.h>
#endif

namespace chronovault {
namespace {

// CVB1 || key id || nonce is associated data. The tag precedes ciphertext.
constexpr std::array<std::uint8_t, 4> kMagic{'C', 'V', 'B', '1'};
constexpr std::size_t kKeySize = 32;
constexpr std::size_t kIdSize = 16;
constexpr std::size_t kNonceOffset = kMagic.size() + kIdSize;
constexpr std::size_t kHeaderSize = kNonceOffset + 24;
constexpr std::size_t kOverhead = kHeaderSize + 16;

bool random_nonce(std::uint8_t* nonce) {
#if defined(_WIN32)
    return BCryptGenRandom(nullptr, nonce, 24, BCRYPT_USE_SYSTEM_PREFERRED_RNG) == 0;
#elif defined(__APPLE__)
    return SecRandomCopyBytes(kSecRandomDefault, 24, nonce) == errSecSuccess;
#else
    // /dev/urandom also works on Android API levels without getrandom().
    int fd = ::open("/dev/urandom", O_RDONLY | O_CLOEXEC);
    if (fd == -1) return false;
    std::size_t done = 0;
    while (done < 24) {
        auto n = ::read(fd, nonce + done, 24 - done);
        if (n < 0 && errno == EINTR) continue;
        if (n <= 0) break;
        done += static_cast<std::size_t>(n);
    }
    ::close(fd);
    return done == 24;
#endif
}

const std::uint8_t* bytes(std::string_view s) {
    return reinterpret_cast<const std::uint8_t*>(s.data());
}

class XChaCha20Cipher final : public IBlobCipher {
public:
    XChaCha20Cipher(std::span<const std::uint8_t> key, std::string_view workspace_id) {
        constexpr std::string_view info = "ChronoVault/blob/CVB1";
        crypto_sha512_hkdf(material_.data(), material_.size(), key.data(), key.size(),
                           bytes(workspace_id), workspace_id.size(), bytes(info), info.size());
    }
    XChaCha20Cipher(const XChaCha20Cipher&) = delete;
    XChaCha20Cipher& operator=(const XChaCha20Cipher&) = delete;
    ~XChaCha20Cipher() override { crypto_wipe(material_.data(), material_.size()); }

    std::size_t overhead() const override { return kOverhead; }

    std::string key_id() const override {
        Sha256::Digest id{};
        std::copy_n(id_bytes(), kIdSize, id.begin());
        return "cvb1:" + Sha256::hex(id).substr(0, kIdSize * 2);
    }

    std::string address(std::string_view hash) const override {
        std::array<std::uint8_t, 64> mac{};
        crypto_sha512_hmac(mac.data(), material_.data() + kKeySize, kKeySize, bytes(hash), hash.size());
        Sha256::Digest name{};
        std::copy_n(mac.begin(), name.size(), name.begin());
        return Sha256::hex(name);
    }

    Result<Bytes> encrypt(const Bytes& plain) const override {
        if (plain.size() > plain.max_size() - kOverhead)
            return Error{ErrorCode::invalid_argument, "blob too large"};
        Bytes out(kOverhead + plain.size());
        std::copy(kMagic.begin(), kMagic.end(), out.begin());
        std::copy_n(id_bytes(), kIdSize, out.data() + kMagic.size());
        auto* nonce = out.data() + kNonceOffset;
        if (!random_nonce(nonce)) return Error{ErrorCode::crypto_error, "cannot generate blob nonce"};
        crypto_aead_lock(out.data() + kOverhead, out.data() + kHeaderSize, material_.data(),
                         nonce, out.data(), kHeaderSize, plain.data(), plain.size());
        return out;
    }

    Result<Bytes> decrypt(const Bytes& blob) const override {
        if (blob.size() < kOverhead || !std::equal(kMagic.begin(), kMagic.end(), blob.begin()) ||
            !std::equal(id_bytes(), id_bytes() + kIdSize, blob.data() + kMagic.size()))
            return Error{ErrorCode::crypto_error, "invalid blob header or key"};
        Bytes plain(blob.size() - kOverhead);
        if (crypto_aead_unlock(plain.data(), blob.data() + kHeaderSize, material_.data(),
                               blob.data() + kNonceOffset, blob.data(), kHeaderSize,
                               blob.data() + kOverhead, plain.size()) != 0)
            return Error{ErrorCode::crypto_error, "blob authentication failed"};
        return plain;
    }

private:
    // Separate HKDF output slices for AEAD, HMAC, and a public key identifier.
    std::array<std::uint8_t, 2 * kKeySize + kIdSize> material_{};
    const std::uint8_t* id_bytes() const { return material_.data() + 2 * kKeySize; }
};

} // namespace

Result<std::shared_ptr<const IBlobCipher>> make_xchacha20_cipher(
    std::span<const std::uint8_t> key, std::string_view workspace_id) {
    if (key.size() != kKeySize) return Error{ErrorCode::invalid_argument, "workspace key must be 32 bytes"};
    auto id = Uuid::parse(workspace_id);
    if (!id || id->is_nil()) return Error{ErrorCode::invalid_argument, "invalid workspace id"};
    std::shared_ptr<const IBlobCipher> cipher = std::make_shared<XChaCha20Cipher>(key, id->to_string());
    return cipher;
}

} // namespace chronovault
