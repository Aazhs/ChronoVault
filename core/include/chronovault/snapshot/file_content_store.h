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

class FileContentStore final : public IContentStore {
public:
    /// Creates directories, sweeps leftover temp files.
    static Result<std::unique_ptr<FileContentStore>> open(std::filesystem::path state_dir,
                                                          std::shared_ptr<const IBlobCipher> cipher = nullptr);

    Result<std::string> put(const Bytes& data) override;
    Result<Bytes> get(std::string_view hash) const override;
    bool contains(std::string_view hash) const override;

    /// Path of the stored (possibly encrypted) blob for a valid hash.
    std::filesystem::path blob_path(std::string_view hash) const;
    const std::filesystem::path& state_dir() const noexcept { return dir_; }

private:
    FileContentStore(std::filesystem::path dir, std::shared_ptr<const IBlobCipher> cipher);
    std::filesystem::path dir_;
    std::shared_ptr<const IBlobCipher> cipher_;
};

} // namespace chronovault
