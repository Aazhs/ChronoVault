#pragma once
// Encrypted blob boundary (CV-04).
//
// FileContentStore applies an IBlobCipher at the store boundary: the content
// hash is ALWAYS computed over plaintext; only ciphertext reaches disk (and,
// later, the cloud uploader, which reads the stored bytes). Production builds
// must plug in a platform AEAD (AES-256-GCM or ChaCha20-Poly1305) behind this
// interface; none is implemented here because the core has no crypto deps.

#include "chronovault/storage.h"

#include <array>
#include <cstdint>
#include <string>

namespace chronovault {

class IBlobCipher {
public:
    virtual ~IBlobCipher() = default;
    /// Identifies the key (never the key itself) for rotation/diagnostics.
    virtual std::string key_id() const = 0;
    virtual Result<Bytes> encrypt(const Bytes& plaintext) const = 0;
    /// Must return ErrorCode::crypto_error if the blob cannot be decrypted
    /// (wrong key, truncated or tampered ciphertext).
    virtual Result<Bytes> decrypt(const Bytes& ciphertext) const = 0;
};

/// Identity cipher: blobs are stored as plaintext.
class NullCipher final : public IBlobCipher {
public:
    std::string key_id() const override { return "none"; }
    Result<Bytes> encrypt(const Bytes& plaintext) const override { return plaintext; }
    Result<Bytes> decrypt(const Bytes& ciphertext) const override { return ciphertext; }
};

/// TEST-ONLY. NOT SECURE. A repeating-key XOR with a 4-byte key check, used
/// solely to prove that the encryption boundary works (stored bytes differ
/// from plaintext, round-trips, wrong key => crypto_error). Never ship it as
/// a production cipher; replace with an AEAD (AES-GCM / ChaCha20-Poly1305).
class XorTestCipher final : public IBlobCipher {
public:
    explicit XorTestCipher(std::string key);
    std::string key_id() const override;
    Result<Bytes> encrypt(const Bytes& plaintext) const override;
    Result<Bytes> decrypt(const Bytes& ciphertext) const override;

private:
    std::string key_;
    std::array<std::uint8_t, 4> check_{};
};

} // namespace chronovault
