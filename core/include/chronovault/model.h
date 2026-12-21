#pragma once
// Core domain records shared by ops (CV-02), graph (CV-03), sync (CV-05) and
// the C ABI. Mirrors contracts/operation.schema.json exactly; JSON helpers
// live in model_json.h.

#include "chronovault/error.h"

#include <cstdint>
#include <optional>
#include <string>
#include <string_view>
#include <vector>

namespace chronovault {

/// Per-call counters. Plaintext sizes except for confirmed uploaded payloads.
struct DeltaStats {
    std::uint64_t logical_bytes_changed = 0;
    std::uint64_t new_chunk_bytes = 0;
    std::uint64_t reused_chunk_bytes = 0;
    std::uint64_t uploaded_bytes = 0;
    std::uint64_t unavailable_blobs = 0;
    friend bool operator==(const DeltaStats&, const DeltaStats&) = default;
};

enum class OperationKind { create, edit, rename, move, del, restore };  // "delete" in JSON

std::string_view to_string(OperationKind kind) noexcept;
Result<OperationKind> operation_kind_from_string(std::string_view s);

/// Input from the UI (OperationRequest).
struct OperationRequest {
    OperationKind kind = OperationKind::create;
    std::string path;
    std::optional<std::string> new_path;                 // rename/move
    std::optional<std::string> content_base64;           // create/edit
    std::optional<std::string> restore_from_version_id;  // restore
};

/// Applied, immutable operation (Operation).
struct Operation {
    std::string id;
    std::string workspace_id;
    std::string device_id;
    OperationKind kind = OperationKind::create;
    std::string path;
    std::optional<std::string> new_path;
    std::optional<std::string> parent_version_id;
    std::string version_id;
    std::optional<std::string> before_hash;
    std::optional<std::string> after_hash;
    std::optional<std::string> restore_from_version_id;
    std::optional<std::string> reverts_operation_id;
    std::uint64_t lamport = 0;
    std::string created_at;  // RFC 3339 UTC, millisecond precision
    std::string idempotency_key;
    /// CV-14: hash of the version this operation created, as claimed by the
    /// device that recorded it. Not part of operation_hash(); importers
    /// recompute it and reject a mismatch.
    std::optional<std::string> version_hash;

    friend bool operator==(const Operation&, const Operation&) = default;
};

struct Version {
    std::string id;
    std::vector<std::string> parent_ids;  // empty for root, max 2
    std::string branch_id;
    std::optional<std::string> operation_id;
    std::optional<std::string> manifest_id;
    std::string label;
    std::uint64_t lamport = 0;
    std::string created_at;
    /// CV-14 tamper-evident chain (see chronovault/integrity.h). Filled by
    /// VersionTree on insert; never trusted from outside without recomputation.
    std::optional<std::string> operation_hash;  // hash of the canonical operation record
    std::optional<std::string> version_hash;    // chains id, lamport, operation_hash and parent hashes

    friend bool operator==(const Version&, const Version&) = default;
};

enum class BranchOrigin { main, user, conflict };
std::string_view to_string(BranchOrigin origin) noexcept;
Result<BranchOrigin> branch_origin_from_string(std::string_view s);

struct Branch {
    std::string id;
    std::string name;
    std::string head_version_id;
    std::optional<std::string> base_version_id;
    BranchOrigin origin = BranchOrigin::user;
    std::string created_at;

    friend bool operator==(const Branch&, const Branch&) = default;
};

/// Current UTC time as RFC 3339 with milliseconds, e.g. "2026-01-02T03:04:05.678Z".
std::string now_rfc3339();

/// Base64 (RFC 4648, standard alphabet, padded).
std::string base64_encode(std::string_view bytes);
Result<std::string> base64_decode(std::string_view text);

} // namespace chronovault
