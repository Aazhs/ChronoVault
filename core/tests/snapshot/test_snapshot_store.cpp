#include "snapshot_test_util.h"
#include "test_harness.h"

#include "chronovault/model.h"
#include "chronovault/sha256.h"
#include "chronovault/snapshot/file_content_store.h"

#include <algorithm>
#include <fstream>

using namespace chronovault;
using sntest::TempDir;
namespace fs = std::filesystem;

namespace {
std::unique_ptr<FileContentStore> open_store(const fs::path& p, std::shared_ptr<const IBlobCipher> c = nullptr) {
    auto s = FileContentStore::open(p, std::move(c));
    return s.ok() ? std::move(s).value() : nullptr;
}
Bytes slurp(const fs::path& p) {
    std::ifstream f(p, std::ios::binary);
    return Bytes((std::istreambuf_iterator<char>(f)), std::istreambuf_iterator<char>());
}
void spit(const fs::path& p, const Bytes& b) {
    std::ofstream f(p, std::ios::binary | std::ios::trunc);
    f.write(reinterpret_cast<const char*>(b.data()), static_cast<std::streamsize>(b.size()));
}
} // namespace

CV_TEST(store_put_get_layout_dedup) {
    TempDir d;
    auto s = open_store(d.path);
    CV_REQUIRE(s);
    Bytes data = to_bytes("hello world");
    auto h = s->put(data);
    CV_REQUIRE(h.ok());
    CV_CHECK_EQ(*h, content_hash(std::string_view("hello world")));
    std::string hex = h->substr(7);
    CV_CHECK(fs::is_regular_file(d.path / "blobs" / hex.substr(0, 2) / hex.substr(2)));
    CV_CHECK(s->contains(*h));
    CV_CHECK(!s->contains("sha256:" + std::string(64, '0')));
    CV_CHECK(!s->contains("garbage"));
    auto before = fs::last_write_time(s->blob_path(*h));
    auto h2 = s->put(data);
    CV_CHECK(h2.ok() && *h2 == *h);
    CV_CHECK(fs::last_write_time(s->blob_path(*h)) == before);  // no-op
    auto g = s->get(*h);
    CV_REQUIRE(g.ok());
    CV_CHECK(*g == data);
    CV_CHECK_EQ(s->get("sha256:" + std::string(64, 'a')).code(), ErrorCode::not_found);
    CV_CHECK_EQ(s->get("bad").code(), ErrorCode::invalid_argument);
    // empty blob
    auto he = s->put({});
    CV_REQUIRE(he.ok());
    CV_CHECK(s->get(*he)->empty());
}

CV_TEST(store_persists_across_reopen) {
    TempDir d;
    std::string h;
    {
        auto s = open_store(d.path);
        h = *s->put(to_bytes("persist"));
    }
    auto s = open_store(d.path);
    CV_REQUIRE(s);
    CV_CHECK(s->contains(h));
    CV_CHECK_EQ(to_string(*s->get(h)), std::string("persist"));
}

CV_TEST(store_detects_tampered_blob) {
    TempDir d;
    auto s = open_store(d.path);
    auto h = *s->put(to_bytes("important data"));
    spit(s->blob_path(h), to_bytes("important dat!"));
    CV_CHECK_EQ(s->get(h).code(), ErrorCode::integrity_failure);
    spit(s->blob_path(h), {});  // truncated
    CV_CHECK_EQ(s->get(h).code(), ErrorCode::integrity_failure);
}

CV_TEST(store_interrupted_write_is_harmless) {
    TempDir d;
    Bytes data = sntest::random_bytes(5000, 9);
    std::string h = content_hash(std::span<const std::uint8_t>(data));
    std::string hex = h.substr(7);
    {
        auto s = open_store(d.path);
        CV_REQUIRE(s);
    }
    // Simulate a crash mid-write: truncated temp files in tmp/ and next to the shard.
    spit(d.path / "tmp" / ".cvtmp-dead-1", Bytes(data.begin(), data.begin() + 100));
    fs::create_directories(d.path / "blobs" / hex.substr(0, 2));
    spit(d.path / "blobs" / hex.substr(0, 2) / ".cvtmp-dead-2", Bytes(data.begin(), data.begin() + 10));
    auto s = open_store(d.path);  // sweeps tmp/
    CV_REQUIRE(s);
    CV_CHECK(fs::is_empty(d.path / "tmp"));
    CV_CHECK(!s->contains(h));  // partial data never visible under the final name
    CV_CHECK_EQ(s->get(h).code(), ErrorCode::not_found);
    CV_CHECK(s->put(data).ok());
    CV_CHECK(*s->get(h) == data);
}

CV_TEST(store_cipher_boundary) {
    TempDir d;
    auto cipher = std::make_shared<XorTestCipher>("k1");
    auto s = open_store(d.path, cipher);
    Bytes data = to_bytes("plaintext secret plaintext secret");
    auto h = s->put(data);
    CV_REQUIRE(h.ok());
    CV_CHECK_EQ(*h, content_hash(std::span<const std::uint8_t>(data)));  // hash is of plaintext
    Bytes raw = slurp(s->blob_path(*h));
    CV_CHECK(raw != data);
    CV_CHECK(std::search(raw.begin(), raw.end(), data.begin(), data.begin() + 9) == raw.end());
    CV_CHECK(*s->get(*h) == data);

    // Wrong key => crypto_error.
    auto wrong = open_store(d.path, std::make_shared<XorTestCipher>("other"));
    CV_CHECK_EQ(wrong->get(*h).code(), ErrorCode::crypto_error);
    // Reading encrypted blobs without cipher => hash mismatch.
    auto none = open_store(d.path);
    CV_CHECK_EQ(none->get(*h).code(), ErrorCode::integrity_failure);
    // Corrupted ciphertext (same key) => integrity_failure; garbage header => crypto_error.
    raw[raw.size() - 1] ^= 0xFF;
    spit(s->blob_path(*h), raw);
    CV_CHECK_EQ(s->get(*h).code(), ErrorCode::integrity_failure);
    spit(s->blob_path(*h), to_bytes("xx"));
    CV_CHECK_EQ(s->get(*h).code(), ErrorCode::crypto_error);
    CV_CHECK(!cipher->key_id().empty());
}

CV_TEST(null_cipher_is_identity) {
    NullCipher n;
    Bytes b = to_bytes("abc");
    CV_CHECK(*n.encrypt(b) == b);
    CV_CHECK(*n.decrypt(b) == b);
}

CV_TEST(cvb1_matches_independent_xchacha20_and_hkdf_vector) {
    // Python cryptography HKDF-SHA512 and PyNaCl XChaCha20-Poly1305-IETF,
    // key bytes 0..31, nonce bytes 0..23, plaintext "hello world".
    Bytes key(32);
    for (std::size_t i = 0; i < key.size(); ++i) key[i] = static_cast<std::uint8_t>(i);
    const auto workspace = "11111111-2222-4333-8444-555555555555";
    auto cipher = make_xchacha20_cipher(key, workspace).value();
    auto hash = content_hash("hello world");
    CV_CHECK_EQ(cipher->key_id(), "cvb1:1492a4f8814678a4c5a6b5cde6be016c");
    CV_CHECK_EQ(cipher->address(hash), "694d4796d5968e9d52b590b6991985f6281559c48511d49f94fcbe3adb8c2345");
    auto payload = base64_decode("Q1ZCMRSSpPiBRnikxaa1zea+AWwAAQIDBAUGBwgJCgsMDQ4PEBESExQVFhd9mqKL"
                                 "fiSbpry09mVGMuyGq3lIx09ToH6zfMc=");
    CV_REQUIRE(payload.ok());
    auto plain = cipher->decrypt(to_bytes(*payload));
    CV_REQUIRE(plain.ok());
    CV_CHECK_EQ(to_string(*plain), "hello world");

    auto other = make_xchacha20_cipher(key, "21111111-2222-4333-8444-555555555555").value();
    CV_CHECK(other->address(hash) != cipher->address(hash));
    CV_CHECK_EQ(other->decrypt(to_bytes(*payload)).code(), ErrorCode::crypto_error);
    CV_CHECK_EQ(make_xchacha20_cipher(Bytes(31), workspace).code(), ErrorCode::invalid_argument);
}

CV_TEST(encrypted_transfer_authenticates_before_atomic_publication) {
    TempDir a, b;
    const auto workspace = "11111111-2222-4333-8444-555555555555";
    auto cipher = make_xchacha20_cipher(Bytes(32, 7), workspace).value();
    auto wrong = make_xchacha20_cipher(Bytes(32, 8), workspace).value();
    auto source = open_store(a.path, cipher);
    auto dest = open_store(b.path, make_xchacha20_cipher(Bytes(32, 7), workspace).value());
    CV_REQUIRE(source && dest);
    const Bytes secret = to_bytes("private file contents for two devices");
    auto hash = source->put(secret).value();
    auto blob = source->export_blob(hash).value();
    CV_CHECK_EQ(slurp(source->blob_path(hash)), blob);
    CV_CHECK(std::search(blob.begin(), blob.end(), secret.begin(), secret.end()) == blob.end());
    CV_CHECK_EQ(blob.size(), secret.size() + 60);
    auto second = cipher->encrypt(secret).value();
    CV_CHECK(!std::equal(blob.begin() + 20, blob.begin() + 44, second.begin() + 20));
    CV_CHECK_EQ(wrong->decrypt(blob).code(), ErrorCode::crypto_error);
    CV_CHECK(wrong->address(hash) != cipher->address(hash));
    CV_CHECK_EQ(dest->blob_info(hash)->address, source->blob_info(hash)->address);
    CV_CHECK(!dest->blob_info(hash)->present);

    // Corrupt each header field, the tag and the ciphertext independently.
    for (auto i : {0, 4, 20, 44, 60}) {
        auto bad = blob;
        bad[i] ^= 1;
        CV_CHECK_EQ(dest->import_blob(hash, bad).code(), ErrorCode::crypto_error);
    }
    CV_CHECK_EQ(dest->import_blob(hash, {}).code(), ErrorCode::crypto_error);
    CV_CHECK_EQ(dest->import_blob(hash, Bytes(blob.begin(), blob.end() - 1)).code(), ErrorCode::crypto_error);
    CV_CHECK_EQ(dest->import_blob(hash, secret).code(), ErrorCode::crypto_error);
    auto other = content_hash("other");
    CV_CHECK_EQ(dest->import_blob(other, blob).code(), ErrorCode::integrity_failure);
    CV_CHECK(!dest->contains(hash) && !dest->contains(other));

    CV_REQUIRE(dest->import_blob(hash, blob).ok());
    CV_CHECK_EQ(dest->get(hash).value(), secret);
    CV_REQUIRE(dest->import_blob(hash, second).ok());
    CV_CHECK_EQ(dest->export_blob(hash).value(), blob);
    auto bad = blob;
    bad.back() ^= 1;
    CV_CHECK_EQ(dest->import_blob(hash, bad).code(), ErrorCode::crypto_error);
    CV_CHECK_EQ(dest->get(hash).value(), secret);
    spit(dest->blob_path(hash), bad);
    CV_CHECK_EQ(dest->export_blob(hash).code(), ErrorCode::crypto_error);
    CV_REQUIRE(dest->import_blob(hash, blob).ok());
    CV_CHECK_EQ(dest->get(hash).value(), secret);

    auto empty = source->put({}).value();
    CV_REQUIRE(dest->import_blob(empty, source->export_blob(empty).value()).ok());
    CV_CHECK(dest->get(empty)->empty());
}

CV_TEST_MAIN()
