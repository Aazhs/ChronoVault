// create_snapshot / restore_snapshot / read_entry (CV-04).
#include "chronovault/snapshot/manifest.h"

#include "chronovault/sha256.h"
#include "chronovault/uuid.h"

#include <algorithm>
#include <set>

namespace chronovault {

Result<SnapshotManifest> create_snapshot(IWorkspaceFs& fs, IContentStore& store, const std::string& workspace_id,
                                         const std::optional<std::string>& version_id, const LongOpContext& ctx,
                                         const ChunkerConfig& chunker, const SnapshotManifest* previous) {
    using R = Result<SnapshotManifest>;
    CV_RETURN_IF_ERROR(chunker.validate());
    if (!Uuid::is_valid(workspace_id)) return R(ErrorCode::invalid_argument, "workspace_id is not a UUID");
    if (version_id && !Uuid::is_valid(*version_id)) return R(ErrorCode::invalid_argument, "version_id is not a UUID");
    CV_RETURN_IF_ERROR(ctx.check_cancel());

    if (previous && previous->workspace_id != workspace_id)
        return R(ErrorCode::invalid_argument, "snapshot baseline belongs to another workspace");
    auto prior = previous ? manifest_hashes(*previous) : std::map<std::string, std::string>{};
    auto listed = fs.scan_files(ctx);
    CV_RETURN_IF_ERROR(listed);
    std::vector<FileEntry> files = std::move(listed).value();
    std::sort(files.begin(), files.end(), [](const FileEntry& a, const FileEntry& b) { return a.path < b.path; });
    ctx.report("scan", files.size(), files.size());

    std::uint64_t bytes_total = 0;
    for (const auto& f : files) bytes_total += f.size;
    std::uint64_t bytes_done = 0;

    SnapshotManifest m;
    m.id = new_id();
    m.workspace_id = workspace_id;
    m.version_id = version_id;
    m.created_at = now_rfc3339();

    for (const auto& f : files) {
        CV_RETURN_IF_ERROR(ctx.check_cancel());
        auto data = fs.read(f.path);
        CV_RETURN_IF_ERROR(data);
        ManifestEntry e;
        e.path = f.path;
        e.size = data->size();
        e.hash = content_hash(std::span<const std::uint8_t>(*data));
        auto old = prior.find(e.path);
        if (old == prior.end() || old->second != e.hash) m.delta_stats.logical_bytes_changed += e.size;
        std::size_t off = 0;
        for (std::size_t len : chunk_sizes(*data, chunker)) {
            CV_RETURN_IF_ERROR(ctx.check_cancel());
            Bytes chunk(data->begin() + static_cast<std::ptrdiff_t>(off),
                        data->begin() + static_cast<std::ptrdiff_t>(off + len));
            bool inserted = false;
            auto h = store.put_counted(chunk, inserted);
            CV_RETURN_IF_ERROR(h);
            (inserted ? m.delta_stats.new_chunk_bytes : m.delta_stats.reused_chunk_bytes) += len;
            e.chunks.push_back(ChunkRef{*h, off, len});
            off += len;
            bytes_done += len;
            bytes_total = std::max(bytes_total, bytes_done);
            ctx.report("hash", bytes_done, bytes_total);
        }
        m.total_size += e.size;
        m.entries.push_back(std::move(e));
    }
    CV_RETURN_IF_ERROR(ctx.check_cancel());
    m.manifest_hash = compute_manifest_hash(m.entries);
    return m;
}

Result<Bytes> read_entry(const ManifestEntry& entry, const IContentStore& store) {
    Bytes out;
    out.reserve(static_cast<std::size_t>(entry.size));
    for (const auto& c : entry.chunks) {
        auto b = store.get(c.hash);  // verifies chunk integrity
        CV_RETURN_IF_ERROR(b);
        if (b->size() != c.size)
            return Result<Bytes>(ErrorCode::integrity_failure, "chunk size mismatch in " + entry.path);
        out.insert(out.end(), b->begin(), b->end());
    }
    if (out.size() != entry.size || content_hash(std::span<const std::uint8_t>(out)) != entry.hash)
        return Result<Bytes>(ErrorCode::integrity_failure, "file hash mismatch: " + entry.path);
    return out;
}

Result<Bytes> read_file_from_manifest(const SnapshotManifest& m, const IContentStore& store,
                                      std::string_view path) {
    auto it = std::lower_bound(m.entries.begin(), m.entries.end(), path,
                               [](const ManifestEntry& e, std::string_view p) { return e.path < p; });
    if (it == m.entries.end() || it->path != path)
        return Result<Bytes>(ErrorCode::not_found, "path not in manifest: " + std::string(path));
    return read_entry(*it, store);
}

Status restore_snapshot(const SnapshotManifest& m, const IContentStore& store, IWorkspaceFs& fs,
                        const LongOpContext& ctx, const RestoreOptions& options) {
    CV_RETURN_IF_ERROR(ctx.check_cancel());
    CV_RETURN_IF_ERROR(verify_manifest(m));
    if (options.path && options.remove_extraneous)
        return Status(ErrorCode::invalid_argument, "remove_extraneous cannot be combined with a single path");

    std::vector<const ManifestEntry*> todo;
    for (const auto& e : m.entries) {
        if (options.path && e.path != *options.path) continue;
        todo.push_back(&e);
    }
    if (options.path && todo.empty())
        return Status(ErrorCode::not_found, "path not in manifest: " + *options.path);

    // Pre-flight: every chunk must be present before we touch the workspace.
    std::uint64_t total = 0;
    for (const auto* e : todo) {
        CV_RETURN_IF_ERROR(ctx.check_cancel());
        for (const auto& c : e->chunks)
            if (!store.contains(c.hash))
                return Status(ErrorCode::not_found, "missing chunk " + c.hash + " for " + e->path);
        total += e->size;
    }

    std::uint64_t done = 0;
    for (const auto* e : todo) {
        CV_RETURN_IF_ERROR(ctx.check_cancel());
        auto data = read_entry(*e, store);  // verifies chunks + file hash before writing
        CV_RETURN_IF_ERROR(data);
        bool same = false;
        if (fs.exists(e->path)) {
            auto cur = fs.read(e->path);
            same = cur.ok() && cur->size() == data->size() &&
                   content_hash(std::span<const std::uint8_t>(*cur)) == e->hash;
        }
        if (!same) CV_RETURN_IF_ERROR(fs.write(e->path, *data));
        done += e->size;
        ctx.report("restore", done, total);
    }

    if (options.remove_extraneous) {
        auto listed = fs.scan_files(ctx);
        CV_RETURN_IF_ERROR(listed);
        std::set<std::string> keep;
        for (const auto& e : m.entries) keep.insert(e.path);
        for (const auto& f : *listed) {
            CV_RETURN_IF_ERROR(ctx.check_cancel());
            if (!keep.count(f.path)) CV_RETURN_IF_ERROR(fs.remove(f.path));
        }
    }
    return {};
}

} // namespace chronovault
