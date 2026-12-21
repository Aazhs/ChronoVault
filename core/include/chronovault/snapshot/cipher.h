#pragma once
// Encrypted blob boundary (CV-04).
//
// FileContentStore applies an IBlobCipher at the store boundary: the content
// hash always identifies plaintext. The stored bytes are also the transfer
// payload. A keyed cipher supplies a separate opaque remote address.

#include "chronovault/storage.h"

#include <array>
#include <cstdint>
#include <memory>
#include <span>
#include <string>

namespace chronovault {

class IBlobCipher {
public:
    virtual ~IBlobCipher() = default;
    /// Identifies the key (never the key itself) for rotation/diagnostics.
    virtual std::string key_id() const = 0;
    /// Storage object name for a validated sha256:<hex> content hash.
    virtual std::string address(std::string_view hash) const { return std::string(hash.substr(7)); }
    /// Fixed number of bytes added by the stored envelope.
    virtual std::size_t overhead() const { return 0; }
    virtual Result<Bytes> encrypt(const Bytes& plaintext) const = 0;
    /// Must return ErrorCode::crypto_error if the blob cannot be decrypted
    /// (wrong key, truncated or tampered ciphertext).
    virtual Result<Bytes> decrypt(const Bytes& ciphertext) const = 0;
};

/// XChaCha20-Poly1305 with workspace-scoped encryption and addressing keys.
/// Supply a random 32-byte key and the canonical workspace UUID. The caller
/// owns the input key and can wipe it immediately after this call.
Result<std::shared_ptr<const IBlobCipher>> make_xchacha20_cipher(
    std::span<const std::uint8_t> key, std::string_view workspace_id);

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
    std::size_t overhead() const override { return 8; }
    Result<Bytes> encrypt(const Bytes& plaintext) const override;
    Result<Bytes> decrypt(const Bytes& ciphertext) const override;

private:
    std::string key_;
    std::array<std::uint8_t, 4> check_{};
};

} // namespace chronovault
