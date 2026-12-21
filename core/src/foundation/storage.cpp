#include "chronovault/storage.h"

#include "chronovault/path_guard.h"
#include "chronovault/sha256.h"

namespace chronovault {

Result<std::string> IContentStore::put_counted(const Bytes& data, bool& inserted) {
    inserted = !contains(content_hash(data));
    return put(data);
}

Result<std::string> MemoryContentStore::put(const Bytes& data) {
    bool inserted;
    return put_counted(data, inserted);
}

Result<std::string> MemoryContentStore::put_counted(const Bytes& data, bool& inserted) {
    auto hash = content_hash(data);
    std::lock_guard lock(mu_);
    inserted = blobs_.try_emplace(hash, data).second;
    return hash;
}

Result<Bytes> MemoryContentStore::get(std::string_view hash) const {
    std::lock_guard lock(mu_);
    auto it = blobs_.find(std::string(hash));
    if (it == blobs_.end()) return Result<Bytes>(ErrorCode::not_found, "blob not found: " + std::string(hash));
    if (content_hash(it->second) != hash)
        return Result<Bytes>(ErrorCode::integrity_failure, "blob hash mismatch: " + std::string(hash));
    return it->second;
}

bool MemoryContentStore::contains(std::string_view hash) const {
    std::lock_guard lock(mu_);
    return blobs_.count(std::string(hash)) > 0;
}

std::size_t MemoryContentStore::size() const {
    std::lock_guard lock(mu_);
    return blobs_.size();
}

bool MemoryWorkspaceFs::exists(std::string_view path) const {
    auto p = normalize_relative_path(path);
    if (!p) return false;
    std::lock_guard lock(mu_);
    return files_.count(*p) > 0;
}

Result<Bytes> MemoryWorkspaceFs::read(std::string_view path) const {
    auto p = normalize_relative_path(path);
    CV_RETURN_IF_ERROR(p);
    std::lock_guard lock(mu_);
    auto it = files_.find(*p);
    if (it == files_.end()) return Result<Bytes>(ErrorCode::not_found, "no such file: " + *p);
    return it->second;
}

Status MemoryWorkspaceFs::write(std::string_view path, const Bytes& data) {
    auto p = normalize_relative_path(path);
    CV_RETURN_IF_ERROR(p);
    std::lock_guard lock(mu_);
    files_[*p] = data;
    return {};
}

Status MemoryWorkspaceFs::remove(std::string_view path) {
    auto p = normalize_relative_path(path);
    CV_RETURN_IF_ERROR(p);
    std::lock_guard lock(mu_);
    if (files_.erase(*p) == 0) return Status(ErrorCode::not_found, "no such file: " + *p);
    return {};
}

Status MemoryWorkspaceFs::rename(std::string_view from, std::string_view to) {
    auto f = normalize_relative_path(from);
    CV_RETURN_IF_ERROR(f);
    auto t = normalize_relative_path(to);
    CV_RETURN_IF_ERROR(t);
    std::lock_guard lock(mu_);
    auto it = files_.find(*f);
    if (it == files_.end()) return Status(ErrorCode::not_found, "no such file: " + *f);
    if (files_.count(*t)) return Status(ErrorCode::already_exists, "target exists: " + *t);
    files_[*t] = std::move(it->second);
    files_.erase(*f);
    return {};
}

Result<std::vector<FileEntry>> MemoryWorkspaceFs::list_files() const {
    std::lock_guard lock(mu_);
    std::vector<FileEntry> out;
    out.reserve(files_.size());
    for (const auto& [path, data] : files_) out.push_back({path, data.size(), false});
    return out;
}

} // namespace chronovault
