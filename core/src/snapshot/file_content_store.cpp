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

std::optional<std::pair<std::uint64_t, std::uint64_t>> FileContentStore::blob_sizes(std::string_view hash) const {
    if (!is_valid_content_hash(hash)) return std::nullopt;
    std::error_code ec;
    auto size = fs::file_size(blob_path(hash), ec);
    if (ec || size < cipher_->overhead()) return std::nullopt;
    return std::pair{size - cipher_->overhead(), size};
}

Result<std::string> FileContentStore::put(const Bytes& data) {
    bool inserted;
    return put_counted(data, inserted);
}

Result<std::string> FileContentStore::put_counted(const Bytes& data, bool& inserted) {
    std::string hash = content_hash(std::span<const std::uint8_t>(data));
    inserted = !contains(hash);
    if (!inserted) return hash;  // dedup
    auto enc = cipher_->encrypt(data);
    CV_RETURN_IF_ERROR(enc);
    Status st = detail::atomic_write_file(blob_path(hash), enc->data(), enc->size(), dir_ / "tmp");
    if (!st.ok()) return st.error();
    return hash;
}

Result<BlobInfo> FileContentStore::blob_info(std::string_view hash) const {
    if (!is_valid_content_hash(hash)) return Error{ErrorCode::invalid_argument, "malformed content hash"};
    return BlobInfo{cipher_->address(hash), cipher_->key_id(), contains(hash)};
}

Result<Bytes> FileContentStore::read_blob(std::string_view hash) const {
    if (!is_valid_content_hash(hash))
        return Result<Bytes>(ErrorCode::invalid_argument, "malformed content hash");
    fs::path p = blob_path(hash);
    std::error_code ec;
    if (!fs::is_regular_file(p, ec))
        return Result<Bytes>(ErrorCode::not_found, "blob not found: " + std::string(hash));
    Bytes raw;
    Status st = detail::read_whole_file(p, raw);
    if (!st.ok()) return st.error();
    return raw;
}

Result<Bytes> FileContentStore::verify_blob(std::string_view hash, const Bytes& blob) const {
    auto plain = cipher_->decrypt(blob);
    CV_RETURN_IF_ERROR(plain);
    if (content_hash(std::span<const std::uint8_t>(*plain)) != hash)
        return Result<Bytes>(ErrorCode::integrity_failure, "blob hash mismatch: " + std::string(hash));
    return std::move(plain).value();
}

Result<Bytes> FileContentStore::get(std::string_view hash) const {
    auto raw = read_blob(hash);
    CV_RETURN_IF_ERROR(raw);
    return verify_blob(hash, *raw);
}

Result<Bytes> FileContentStore::export_blob(std::string_view hash) const {
    auto raw = read_blob(hash);
    CV_RETURN_IF_ERROR(raw);
    CV_RETURN_IF_ERROR(verify_blob(hash, *raw));
    return raw;
}

Status FileContentStore::import_blob(std::string_view hash, const Bytes& blob) {
    if (!is_valid_content_hash(hash)) return Error{ErrorCode::invalid_argument, "malformed content hash"};
    CV_RETURN_IF_ERROR(verify_blob(hash, blob));
    // Keep a valid local copy, even if another device used a different nonce.
    // A verified download can also repair a corrupt local copy.
    if (contains(hash) && get(hash).ok()) return {};
    return detail::atomic_write_file(blob_path(hash), blob.data(), blob.size(), dir_ / "tmp");
}

} // namespace chronovault
