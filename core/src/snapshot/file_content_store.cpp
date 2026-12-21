#include "chronovault/snapshot/file_content_store.h"

#include "chronovault/sha256.h"
#include "fs_util.h"

namespace chronovault {

namespace fs = std::filesystem;

FileContentStore::FileContentStore(fs::path dir, std::shared_ptr<const IBlobCipher> cipher)
    : dir_(std::move(dir)), cipher_(std::move(cipher)) {}

Result<std::unique_ptr<FileContentStore>> FileContentStore::open(fs::path state_dir,
                                                                 std::shared_ptr<const IBlobCipher> cipher) {
    if (!cipher) cipher = std::make_shared<NullCipher>();
    std::error_code ec;
    fs::create_directories(state_dir / "blobs", ec);
    if (ec) return Result<std::unique_ptr<FileContentStore>>(ErrorCode::io_error, "cannot create store: " + ec.message());
    // Sweep temp files left by interrupted writes (never visible as blobs).
    fs::path tmp = state_dir / "tmp";
    fs::remove_all(tmp, ec);
    fs::create_directories(tmp, ec);
    if (ec) return Result<std::unique_ptr<FileContentStore>>(ErrorCode::io_error, "cannot create tmp dir: " + ec.message());
    return std::unique_ptr<FileContentStore>(new FileContentStore(std::move(state_dir), std::move(cipher)));
}

fs::path FileContentStore::blob_path(std::string_view hash) const {
    std::string hex(hash.substr(7));
    return dir_ / "blobs" / hex.substr(0, 2) / hex.substr(2);
}

bool FileContentStore::contains(std::string_view hash) const {
    if (!is_valid_content_hash(hash)) return false;
    std::error_code ec;
    return fs::is_regular_file(blob_path(hash), ec);
}

Result<std::string> FileContentStore::put(const Bytes& data) {
    std::string hash = content_hash(std::span<const std::uint8_t>(data));
    if (contains(hash)) return hash;  // dedup
    auto enc = cipher_->encrypt(data);
    CV_RETURN_IF_ERROR(enc);
    Status st = detail::atomic_write_file(blob_path(hash), enc->data(), enc->size(), dir_ / "tmp");
    if (!st.ok()) return st.error();
    return hash;
}

Result<Bytes> FileContentStore::get(std::string_view hash) const {
    if (!is_valid_content_hash(hash))
        return Result<Bytes>(ErrorCode::invalid_argument, "malformed content hash");
    fs::path p = blob_path(hash);
    std::error_code ec;
    if (!fs::is_regular_file(p, ec))
        return Result<Bytes>(ErrorCode::not_found, "blob not found: " + std::string(hash));
    Bytes raw;
    Status st = detail::read_whole_file(p, raw);
    if (!st.ok()) return st.error();
    auto plain = cipher_->decrypt(raw);
    CV_RETURN_IF_ERROR(plain);
    if (content_hash(std::span<const std::uint8_t>(*plain)) != hash)
        return Result<Bytes>(ErrorCode::integrity_failure, "blob hash mismatch: " + std::string(hash));
    return std::move(plain).value();
}

} // namespace chronovault
