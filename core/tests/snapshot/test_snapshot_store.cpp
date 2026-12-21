#include "snapshot_test_util.h"
#include "test_harness.h"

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

CV_TEST_MAIN()
