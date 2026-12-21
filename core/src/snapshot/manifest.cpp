#include "chronovault/snapshot/manifest.h"

#include "chronovault/path_guard.h"
#include "chronovault/sha256.h"
#include "chronovault/uuid.h"

#include <limits>

namespace chronovault {

std::string canonical_manifest_bytes(const std::vector<ManifestEntry>& entries) {
    std::string out = "cvmanifest1\n";
    for (const auto& e : entries) {
        out += "E " + std::to_string(e.path.size()) + " " + e.path + "\n";
        out += std::to_string(e.size) + " " + e.hash + " " + std::to_string(e.chunks.size()) + "\n";
        for (const auto& c : e.chunks)
            out += std::to_string(c.offset) + " " + std::to_string(c.size) + " " + c.hash + "\n";
    }
    return out;
}

std::string compute_manifest_hash(const std::vector<ManifestEntry>& entries) {
    return content_hash(canonical_manifest_bytes(entries));
}

Status verify_manifest(const SnapshotManifest& m) {
    auto bad = [](std::string msg) { return Status(ErrorCode::integrity_failure, std::move(msg)); };
    if (!Uuid::is_valid(m.id)) return bad("manifest id is not a UUID");
    if (!Uuid::is_valid(m.workspace_id)) return bad("workspace_id is not a UUID");
    if (m.version_id && !Uuid::is_valid(*m.version_id)) return bad("version_id is not a UUID");
    if (m.created_at.empty()) return bad("created_at missing");
    if (!is_valid_content_hash(m.manifest_hash)) return bad("malformed manifest_hash");

    std::uint64_t total = 0;
    const std::string* prev = nullptr;
    for (const auto& e : m.entries) {
        auto norm = normalize_relative_path(e.path);
        if (!norm.ok() || *norm != e.path) return bad("path not canonical: " + e.path);
        if (prev && !(*prev < e.path)) return bad("entries not strictly sorted/unique at: " + e.path);
        prev = &e.path;
        if (!is_valid_content_hash(e.hash)) return bad("malformed file hash for " + e.path);
        std::uint64_t off = 0;
        for (const auto& c : e.chunks) {
            if (!is_valid_content_hash(c.hash)) return bad("malformed chunk hash in " + e.path);
            if (c.offset != off) return bad("chunk offsets not contiguous in " + e.path);
            if (c.size > std::numeric_limits<std::uint64_t>::max() - off) return bad("chunk size overflow");
            off += c.size;
        }
        if (off != e.size) return bad("chunk sizes do not sum to file size for " + e.path);
        if (e.size > std::numeric_limits<std::uint64_t>::max() - total) return bad("total size overflow");
        total += e.size;
    }
    if (total != m.total_size) return bad("total_size mismatch");
    if (compute_manifest_hash(m.entries) != m.manifest_hash) return bad("manifest_hash mismatch");
    return {};
}

Json manifest_to_json(const SnapshotManifest& m) {
    Json entries = Json::array();
    for (const auto& e : m.entries) {
        Json chunks = Json::array();
        for (const auto& c : e.chunks) chunks.push_back({{"hash", c.hash}, {"offset", c.offset}, {"size", c.size}});
        entries.push_back({{"path", e.path}, {"size", e.size}, {"hash", e.hash}, {"chunks", std::move(chunks)}});
    }
    Json j = {{"id", m.id},
              {"workspace_id", m.workspace_id},
              {"version_id", m.version_id ? Json(*m.version_id) : Json(nullptr)},
              {"created_at", m.created_at},
              {"entries", std::move(entries)},
              {"total_size", m.total_size},
              {"delta_stats", to_json(m.delta_stats)},
              {"manifest_hash", m.manifest_hash}};
    return j;
}

namespace {

Status shape(const std::string& msg) { return Status(ErrorCode::serialization_error, msg); }

bool get_str(const Json& j, const char* key, std::string& out) {
    auto it = j.find(key);
    if (it == j.end() || !it->is_string()) return false;
    out = it->get<std::string>();
    return true;
}
bool get_u64(const Json& j, const char* key, std::uint64_t& out) {
    auto it = j.find(key);
    if (it == j.end() || !it->is_number_integer()) return false;
    if (!it->is_number_unsigned() && it->get<std::int64_t>() < 0) return false;
    out = it->get<std::uint64_t>();
    return true;
}

} // namespace

Result<SnapshotManifest> manifest_from_json(const Json& j) {
    using R = Result<SnapshotManifest>;
    if (!j.is_object()) return R(shape("manifest must be an object").error());
    SnapshotManifest m;
    if (!get_str(j, "id", m.id) || !get_str(j, "workspace_id", m.workspace_id) ||
        !get_str(j, "created_at", m.created_at) || !get_str(j, "manifest_hash", m.manifest_hash) ||
        !get_u64(j, "total_size", m.total_size))
        return R(shape("manifest missing or mistyped required field").error());
    if (auto stats = j.find("delta_stats"); stats != j.end()) {
        auto& d = m.delta_stats;
        if (!stats->is_object() || !get_u64(*stats, "logical_bytes_changed", d.logical_bytes_changed) ||
            !get_u64(*stats, "new_chunk_bytes", d.new_chunk_bytes) ||
            !get_u64(*stats, "reused_chunk_bytes", d.reused_chunk_bytes) ||
            !get_u64(*stats, "uploaded_bytes", d.uploaded_bytes) ||
            (stats->contains("unavailable_blobs") && !get_u64(*stats, "unavailable_blobs", d.unavailable_blobs)))
            return R(shape("malformed delta_stats").error());
    }
    auto vit = j.find("version_id");
    if (vit != j.end() && !vit->is_null()) {
        if (!vit->is_string()) return R(shape("version_id must be string or null").error());
        m.version_id = vit->get<std::string>();
    }
    auto eit = j.find("entries");
    if (eit == j.end() || !eit->is_array()) return R(shape("entries must be an array").error());
    for (const auto& je : *eit) {
        ManifestEntry e;
        if (!je.is_object() || !get_str(je, "path", e.path) || !get_u64(je, "size", e.size) ||
            !get_str(je, "hash", e.hash))
            return R(shape("malformed manifest entry").error());
        auto cit = je.find("chunks");
        if (cit == je.end() || !cit->is_array()) return R(shape("entry chunks must be an array").error());
        for (const auto& jc : *cit) {
            ChunkRef c;
            if (!jc.is_object() || !get_str(jc, "hash", c.hash) || !get_u64(jc, "offset", c.offset) ||
                !get_u64(jc, "size", c.size))
                return R(shape("malformed chunk").error());
            e.chunks.push_back(std::move(c));
        }
        m.entries.push_back(std::move(e));
    }
    CV_RETURN_IF_ERROR(verify_manifest(m));
    return m;
}

std::map<std::string, std::string> manifest_hashes(const SnapshotManifest& m) {
    std::map<std::string, std::string> out;
    for (const auto& e : m.entries) out.emplace(e.path, e.hash);
    return out;
}

ManifestDiff diff_manifests(const SnapshotManifest& from, const SnapshotManifest& to) {
    auto a = manifest_hashes(from);
    auto b = manifest_hashes(to);
    ManifestDiff d;
    for (const auto& [path, h] : b) {
        auto it = a.find(path);
        if (it == a.end()) d.added.push_back(path);
        else if (it->second != h) d.modified.push_back(path);
    }
    for (const auto& [path, h] : a)
        if (!b.count(path)) d.removed.push_back(path);
    return d;
}

} // namespace chronovault
