#include "chronovault/integrity.h"

#include "chronovault/sha256.h"

#include <algorithm>

namespace chronovault {
namespace {

void field(std::string& out, std::string_view name, std::string_view value) {
    out.append(name);
    out.push_back(' ');
    out.append(std::to_string(value.size()));
    out.push_back(' ');
    out.append(value);
    out.push_back('\n');
}

void opt_field(std::string& out, std::string_view name, const std::optional<std::string>& value) {
    if (value) {
        field(out, name, *value);
    } else {
        out.append(name);
        out.append(" -\n");
    }
}

}  // namespace

std::string canonical_operation_bytes(const Operation& op) {
    std::string out = "cvop1\n";
    field(out, "id", op.id);
    field(out, "workspace_id", op.workspace_id);
    field(out, "device_id", op.device_id);
    field(out, "kind", to_string(op.kind));
    field(out, "path", op.path);
    opt_field(out, "new_path", op.new_path);
    opt_field(out, "parent_version_id", op.parent_version_id);
    field(out, "version_id", op.version_id);
    opt_field(out, "before_hash", op.before_hash);
    opt_field(out, "after_hash", op.after_hash);
    opt_field(out, "restore_from_version_id", op.restore_from_version_id);
    opt_field(out, "reverts_operation_id", op.reverts_operation_id);
    field(out, "lamport", std::to_string(op.lamport));
    field(out, "created_at", op.created_at);
    field(out, "idempotency_key", op.idempotency_key);
    return out;
}

std::string operation_hash(const Operation& op) { return content_hash(canonical_operation_bytes(op)); }

std::string canonical_version_bytes(const Version& v, std::vector<std::string> parent_hashes) {
    std::sort(parent_hashes.begin(), parent_hashes.end());
    std::string out = "cvversion1\n";
    field(out, "id", v.id);
    field(out, "lamport", std::to_string(v.lamport));
    opt_field(out, "operation_id", v.operation_id);
    opt_field(out, "operation_hash", v.operation_hash);
    field(out, "parents", std::to_string(parent_hashes.size()));
    for (const auto& p : parent_hashes) field(out, "parent", p);
    return out;
}

std::string compute_version_hash(const Version& v, std::vector<std::string> parent_hashes) {
    return content_hash(canonical_version_bytes(v, std::move(parent_hashes)));
}

}  // namespace chronovault
