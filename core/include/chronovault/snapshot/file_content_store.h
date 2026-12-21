#pragma once
// FileContentStore (CV-04): durable content-addressed blob store.
//
// Layout under <state_dir>:
//   blobs/<2 hex>/<62 hex>   final blobs (name = hash without "sha256:")
//   tmp/.cvtmp-*             in-flight writes (swept on open())
// A blob only becomes visible under its final name via atomic rename of a
// fully written, fsynced temp file, so a crash can never leave a partial blob
// at a final name. get() decrypts, re-hashes and returns integrity_failure on
// mismatch. Single process per state dir (tmp/ is swept on open).

#include "chronovault/snapshot/cipher.h"
#include "chronovault/storage.h"

#include <filesystem>
#include <memory>

namespace chronovault {

struct BlobInfo {
    std::string address;  // remote object name, independent of local availability
    std::string key_id;
    bool present;
};

class FileContentStore final : public IContentStore {
public:
    /// Creates directories, sweeps leftover temp files.
    static Result<std::unique_ptr<FileContentStore>> open(std::filesystem::path state_dir,
                                                          std::shared_ptr<const IBlobCipher> cipher = nullptr);

    Result<std::string> put(const Bytes& data) override;
    Result<std::string> put_counted(const Bytes& data, bool& inserted) override;
    /// Plaintext and stored sizes for sync statistics, without loading the blob.
    std::optional<std::pair<std::uint64_t, std::uint64_t>> blob_sizes(std::string_view hash) const;
    Result<Bytes> get(std::string_view hash) const override;
    bool contains(std::string_view hash) const override;

    /// Transfer the exact stored bytes. Both directions authenticate and
    /// verify against the caller's expected plaintext hash.
    Result<BlobInfo> blob_info(std::string_view hash) const;
    Result<Bytes> export_blob(std::string_view hash) const;
    Status import_blob(std::string_view hash, const Bytes& blob);

    /// Path of the stored (possibly encrypted) blob for a valid hash.
    std::filesystem::path blob_path(std::string_view hash) const;
    const std::filesystem::path& state_dir() const noexcept { return dir_; }

private:
    FileContentStore(std::filesystem::path dir, std::shared_ptr<const IBlobCipher> cipher);
    Result<Bytes> read_blob(std::string_view hash) const;
    Result<Bytes> verify_blob(std::string_view hash, const Bytes& blob) const;
    std::filesystem::path dir_;
    std::shared_ptr<const IBlobCipher> cipher_;
};

} // namespace chronovault
