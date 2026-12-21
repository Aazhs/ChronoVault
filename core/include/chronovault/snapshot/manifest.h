#pragma once
// Snapshot manifests, creation, restore, diff (CV-04). See docs/core/snapshot.md.

#include "chronovault/cancel.h"
#include "chronovault/model_json.h"
#include "chronovault/snapshot/chunker.h"
#include "chronovault/storage.h"

#include <cstdint>
#include <map>
#include <optional>
#include <string>
#include <vector>

namespace chronovault {

struct ChunkRef {
    std::string hash;           // sha256 of the plaintext chunk
    std::uint64_t offset = 0;
    std::uint64_t size = 0;
    friend bool operator==(const ChunkRef&, const ChunkRef&) = default;
};

struct ManifestEntry {
    std::string path;           // canonical, normalized
    std::uint64_t size = 0;
    std::string hash;           // sha256 of the whole file
    std::vector<ChunkRef> chunks;
    friend bool operator==(const ManifestEntry&, const ManifestEntry&) = default;
};

struct SnapshotManifest {
    std::string id;
    std::string workspace_id;
    std::optional<std::string> version_id;
    std::string created_at;
    std::vector<ManifestEntry> entries;   // strictly sorted by path (byte order)
    std::uint64_t total_size = 0;
    std::string manifest_hash;
    DeltaStats delta_stats;  // excluded from canonical manifest bytes
    friend bool operator==(const SnapshotManifest&, const SnapshotManifest&) = default;
};

/// Canonical, unambiguous serialization of entries (documented in snapshot.md).
std::string canonical_manifest_bytes(const std::vector<ManifestEntry>& entries);
/// content_hash(canonical_manifest_bytes(entries)).
std::string compute_manifest_hash(const std::vector<ManifestEntry>& entries);

/// Full validation: ids, hash formats, sorted unique normalized paths, chunk
/// offsets contiguous and summing to size, total_size, manifest_hash
/// (structural problems and hash mismatch => integrity_failure).
Status verify_manifest(const SnapshotManifest& m);

Json manifest_to_json(const SnapshotManifest& m);
/// Parses + verify_manifest. Shape errors => serialization_error.
Result<SnapshotManifest> manifest_from_json(const Json& j);

/// Scans every file in `fs`, chunks it, stores chunks in `store`. Returns
/// cancelled (no partial manifest) if ctx is cancelled. Progress: "scan"
/// (files found) then "hash" (bytes done / bytes total).
Result<SnapshotManifest> create_snapshot(IWorkspaceFs& fs, IContentStore& store,
                                         const std::string& workspace_id,
                                         const std::optional<std::string>& version_id = std::nullopt,
                                         const LongOpContext& ctx = {},
                                         const ChunkerConfig& chunker = {},
                                         const SnapshotManifest* previous = nullptr);

/// Reassembles one entry, verifying each chunk hash and the file hash.
Result<Bytes> read_entry(const ManifestEntry& entry, const IContentStore& store);
/// Reads `path` as of the manifest (not_found if absent).
Result<Bytes> read_file_from_manifest(const SnapshotManifest& m, const IContentStore& store,
                                      std::string_view path);

struct RestoreOptions {
    std::optional<std::string> path;   // restore only this file
    bool remove_extraneous = false;    // delete workspace files absent from manifest (never default)
};

/// Verifies the manifest and that all needed chunks exist, then writes files
/// atomically (skipping files already identical). Cancellable between files.
Status restore_snapshot(const SnapshotManifest& m, const IContentStore& store, IWorkspaceFs& fs,
                        const LongOpContext& ctx = {}, const RestoreOptions& options = {});

/// path -> whole-file hash.
std::map<std::string, std::string> manifest_hashes(const SnapshotManifest& m);

struct ManifestDiff {
    std::vector<std::string> added;     // in `to` only
    std::vector<std::string> removed;   // in `from` only
    std::vector<std::string> modified;  // in both, hash differs
    bool empty() const { return added.empty() && removed.empty() && modified.empty(); }
};
ManifestDiff diff_manifests(const SnapshotManifest& from, const SnapshotManifest& to);

} // namespace chronovault
