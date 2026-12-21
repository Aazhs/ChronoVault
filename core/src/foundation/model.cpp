#include "chronovault/model.h"
#include "chronovault/model_json.h"
#include "chronovault/path_guard.h"
#include "chronovault/sha256.h"
#include "chronovault/uuid.h"

#include <chrono>
#include <cstdio>
#include <ctime>

namespace chronovault {

Json to_json(const DeltaStats& s) {
    return Json{{"logical_bytes_changed", s.logical_bytes_changed}, {"new_chunk_bytes", s.new_chunk_bytes},
                {"reused_chunk_bytes", s.reused_chunk_bytes}, {"uploaded_bytes", s.uploaded_bytes},
                {"unavailable_blobs", s.unavailable_blobs}};
}

std::string_view to_string(OperationKind k) noexcept {
    switch (k) {
        case OperationKind::create: return "create";
        case OperationKind::edit: return "edit";
        case OperationKind::rename: return "rename";
        case OperationKind::move: return "move";
        case OperationKind::del: return "delete";
        case OperationKind::restore: return "restore";
    }
    return "create";
}

Result<OperationKind> operation_kind_from_string(std::string_view s) {
    if (s == "create") return OperationKind::create;
    if (s == "edit") return OperationKind::edit;
    if (s == "rename") return OperationKind::rename;
    if (s == "move") return OperationKind::move;
    if (s == "delete") return OperationKind::del;
    if (s == "restore") return OperationKind::restore;
    return Result<OperationKind>(ErrorCode::invalid_argument, "unknown operation kind: " + std::string(s));
}

std::string_view to_string(BranchOrigin o) noexcept {
    switch (o) {
        case BranchOrigin::main: return "main";
        case BranchOrigin::user: return "user";
        case BranchOrigin::conflict: return "conflict";
    }
    return "user";
}

Result<BranchOrigin> branch_origin_from_string(std::string_view s) {
    if (s == "main") return BranchOrigin::main;
    if (s == "user") return BranchOrigin::user;
    if (s == "conflict") return BranchOrigin::conflict;
    return Result<BranchOrigin>(ErrorCode::invalid_argument, "unknown branch origin: " + std::string(s));
}

std::string now_rfc3339() {
    using namespace std::chrono;
    auto now = system_clock::now();
    auto ms = duration_cast<milliseconds>(now.time_since_epoch()).count() % 1000;
    std::time_t t = system_clock::to_time_t(now);
    std::tm tm{};
#if defined(_WIN32)
    gmtime_s(&tm, &t);
#else
    gmtime_r(&t, &tm);
#endif
    char buf[96];  // sized for the worst case GCC -Wformat-truncation computes
    std::snprintf(buf, sizeof buf, "%04d-%02d-%02dT%02d:%02d:%02d.%03dZ", tm.tm_year + 1900, tm.tm_mon + 1,
                  tm.tm_mday, tm.tm_hour, tm.tm_min, tm.tm_sec, static_cast<int>(ms));
    return buf;
}

namespace {
constexpr char kB64[] = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";
int b64_value(char c) {
    if (c >= 'A' && c <= 'Z') return c - 'A';
    if (c >= 'a' && c <= 'z') return c - 'a' + 26;
    if (c >= '0' && c <= '9') return c - '0' + 52;
    if (c == '+') return 62;
    if (c == '/') return 63;
    return -1;
}
} // namespace

std::string base64_encode(std::string_view in) {
    std::string out;
    out.reserve((in.size() + 2) / 3 * 4);
    std::size_t i = 0;
    for (; i + 2 < in.size(); i += 3) {
        std::uint32_t n = (std::uint8_t(in[i]) << 16) | (std::uint8_t(in[i + 1]) << 8) | std::uint8_t(in[i + 2]);
        out += {kB64[n >> 18], kB64[(n >> 12) & 63], kB64[(n >> 6) & 63], kB64[n & 63]};
    }
    if (i + 1 == in.size()) {
        std::uint32_t n = std::uint8_t(in[i]) << 16;
        out += {kB64[n >> 18], kB64[(n >> 12) & 63], '=', '='};
    } else if (i + 2 == in.size()) {
        std::uint32_t n = (std::uint8_t(in[i]) << 16) | (std::uint8_t(in[i + 1]) << 8);
        out += {kB64[n >> 18], kB64[(n >> 12) & 63], kB64[(n >> 6) & 63], '='};
    }
    return out;
}

Result<std::string> base64_decode(std::string_view in) {
    if (in.size() % 4 != 0) return Result<std::string>(ErrorCode::invalid_argument, "invalid base64 length");
    std::string out;
    out.reserve(in.size() / 4 * 3);
    for (std::size_t i = 0; i < in.size(); i += 4) {
        int v[4];
        int pad = 0;
        for (int k = 0; k < 4; ++k) {
            char c = in[i + k];
            if (c == '=' && i + 4 == in.size() && k >= 2) {
                v[k] = 0;
                ++pad;
            } else {
                if (pad) return Result<std::string>(ErrorCode::invalid_argument, "invalid base64 padding");
                v[k] = b64_value(c);
                if (v[k] < 0) return Result<std::string>(ErrorCode::invalid_argument, "invalid base64 character");
            }
        }
        std::uint32_t n = (v[0] << 18) | (v[1] << 12) | (v[2] << 6) | v[3];
        out.push_back(static_cast<char>(n >> 16));
        if (pad < 2) out.push_back(static_cast<char>((n >> 8) & 0xFF));
        if (pad < 1) out.push_back(static_cast<char>(n & 0xFF));
    }
    return out;
}

// ---- JSON ----------------------------------------------------------------

namespace {
template <typename T>
void put_opt(Json& j, const char* key, const std::optional<T>& v) {
    if (v) j[key] = *v;
}
void put_nullable(Json& j, const char* key, const std::optional<std::string>& v) {
    j[key] = v ? Json(*v) : Json(nullptr);
}

Error bad(const std::string& what) { return Error{ErrorCode::serialization_error, what}; }

Result<std::string> req_str(const Json& j, const char* key) {
    auto it = j.find(key);
    if (it == j.end() || !it->is_string()) return bad(std::string("missing string field: ") + key);
    return it->get<std::string>();
}
Result<std::string> req_uuid(const Json& j, const char* key) {
    auto s = req_str(j, key);
    CV_RETURN_IF_ERROR(s);
    if (!Uuid::is_valid(*s)) return bad(std::string("invalid uuid in field: ") + key);
    return Uuid::parse(*s)->to_string();
}
Result<std::optional<std::string>> opt_str(const Json& j, const char* key) {
    auto it = j.find(key);
    if (it == j.end() || it->is_null()) return std::optional<std::string>{};
    if (!it->is_string()) return bad(std::string("field must be string: ") + key);
    return std::optional<std::string>(it->get<std::string>());
}
Result<std::optional<std::string>> opt_uuid(const Json& j, const char* key) {
    auto s = opt_str(j, key);
    CV_RETURN_IF_ERROR(s);
    if (*s && !Uuid::is_valid(**s)) return bad(std::string("invalid uuid in field: ") + key);
    if (*s) return std::optional<std::string>(Uuid::parse(**s)->to_string());
    return *s;
}
Result<std::optional<std::string>> opt_hash(const Json& j, const char* key) {
    auto s = opt_str(j, key);
    CV_RETURN_IF_ERROR(s);
    if (*s && !is_valid_content_hash(**s)) return bad(std::string("invalid content hash in field: ") + key);
    return *s;
}
Result<std::optional<std::string>> opt_path(const Json& j, const char* key) {
    auto s = opt_str(j, key);
    CV_RETURN_IF_ERROR(s);
    if (!*s) return *s;
    auto p = normalize_relative_path(**s);
    CV_RETURN_IF_ERROR(p);
    return std::optional<std::string>(*p);
}
Result<std::string> req_path(const Json& j, const char* key) {
    auto s = req_str(j, key);
    CV_RETURN_IF_ERROR(s);
    return normalize_relative_path(*s);
}
Result<std::uint64_t> req_u64(const Json& j, const char* key) {
    auto it = j.find(key);
    if (it == j.end() || !it->is_number_unsigned()) {
        if (it != j.end() && it->is_number_integer() && it->get<std::int64_t>() >= 0)
            return static_cast<std::uint64_t>(it->get<std::int64_t>());
        return bad(std::string("missing non-negative integer field: ") + key);
    }
    return it->get<std::uint64_t>();
}
} // namespace

Json to_json(const OperationRequest& r) {
    Json j{{"kind", to_string(r.kind)}, {"path", r.path}};
    put_opt(j, "new_path", r.new_path);
    put_opt(j, "content_base64", r.content_base64);
    put_opt(j, "restore_from_version_id", r.restore_from_version_id);
    return j;
}

Json to_json(const Operation& op) {
    Json j{{"id", op.id},
           {"workspace_id", op.workspace_id},
           {"device_id", op.device_id},
           {"kind", to_string(op.kind)},
           {"path", op.path},
           {"version_id", op.version_id},
           {"lamport", op.lamport},
           {"created_at", op.created_at},
           {"idempotency_key", op.idempotency_key}};
    put_opt(j, "new_path", op.new_path);
    put_nullable(j, "parent_version_id", op.parent_version_id);
    put_nullable(j, "before_hash", op.before_hash);
    put_nullable(j, "after_hash", op.after_hash);
    put_opt(j, "restore_from_version_id", op.restore_from_version_id);
    put_opt(j, "reverts_operation_id", op.reverts_operation_id);
    put_opt(j, "version_hash", op.version_hash);
    return j;
}

Json to_json(const Version& v) {
    Json j{{"id", v.id},
           {"parent_ids", v.parent_ids},
           {"branch_id", v.branch_id},
           {"label", v.label},
           {"lamport", v.lamport},
           {"created_at", v.created_at}};
    put_nullable(j, "operation_id", v.operation_id);
    put_nullable(j, "manifest_id", v.manifest_id);
    put_opt(j, "operation_hash", v.operation_hash);
    put_opt(j, "version_hash", v.version_hash);
    return j;
}

Json to_json(const Branch& b) {
    Json j{{"id", b.id},
           {"name", b.name},
           {"head_version_id", b.head_version_id},
           {"origin", to_string(b.origin)},
           {"created_at", b.created_at}};
    put_nullable(j, "base_version_id", b.base_version_id);
    return j;
}

Result<OperationRequest> operation_request_from_json(const Json& j) {
    if (!j.is_object()) return bad("OperationRequest must be an object");
    OperationRequest r;
    auto kind_s = req_str(j, "kind");
    CV_RETURN_IF_ERROR(kind_s);
    auto kind = operation_kind_from_string(*kind_s);
    CV_RETURN_IF_ERROR(kind);
    r.kind = *kind;
    auto path = req_path(j, "path");
    CV_RETURN_IF_ERROR(path);
    r.path = *path;
    auto np = opt_path(j, "new_path");
    CV_RETURN_IF_ERROR(np);
    r.new_path = *np;
    auto content = opt_str(j, "content_base64");
    CV_RETURN_IF_ERROR(content);
    r.content_base64 = *content;
    auto rf = opt_uuid(j, "restore_from_version_id");
    CV_RETURN_IF_ERROR(rf);
    r.restore_from_version_id = *rf;

    switch (r.kind) {
        case OperationKind::create:
        case OperationKind::edit:
            if (!r.content_base64) return Error{ErrorCode::invalid_argument, "content_base64 required"};
            break;
        case OperationKind::rename:
        case OperationKind::move:
            if (!r.new_path) return Error{ErrorCode::invalid_argument, "new_path required"};
            break;
        case OperationKind::restore:
            if (!r.restore_from_version_id)
                return Error{ErrorCode::invalid_argument, "restore_from_version_id required"};
            break;
        case OperationKind::del: break;
    }
    return r;
}

Result<Operation> operation_from_json(const Json& j) {
    if (!j.is_object()) return bad("Operation must be an object");
    Operation op;
#define CV_TAKE(field, expr)          \
    {                                 \
        auto _v = (expr);             \
        CV_RETURN_IF_ERROR(_v);       \
        op.field = std::move(*_v);    \
    }
    CV_TAKE(id, req_uuid(j, "id"));
    CV_TAKE(workspace_id, req_uuid(j, "workspace_id"));
    CV_TAKE(device_id, req_uuid(j, "device_id"));
    {
        auto s = req_str(j, "kind");
        CV_RETURN_IF_ERROR(s);
        auto k = operation_kind_from_string(*s);
        CV_RETURN_IF_ERROR(k);
        op.kind = *k;
    }
    CV_TAKE(path, req_path(j, "path"));
    CV_TAKE(new_path, opt_path(j, "new_path"));
    CV_TAKE(parent_version_id, opt_uuid(j, "parent_version_id"));
    CV_TAKE(version_id, req_uuid(j, "version_id"));
    CV_TAKE(before_hash, opt_hash(j, "before_hash"));
    CV_TAKE(after_hash, opt_hash(j, "after_hash"));
    CV_TAKE(restore_from_version_id, opt_uuid(j, "restore_from_version_id"));
    CV_TAKE(reverts_operation_id, opt_uuid(j, "reverts_operation_id"));
    CV_TAKE(lamport, req_u64(j, "lamport"));
    CV_TAKE(created_at, req_str(j, "created_at"));
    CV_TAKE(idempotency_key, req_str(j, "idempotency_key"));
    CV_TAKE(version_hash, opt_hash(j, "version_hash"));
#undef CV_TAKE
    if (op.lamport == 0) return bad("lamport must be >= 1");
    return op;
}

Result<Version> version_from_json(const Json& j) {
    if (!j.is_object()) return bad("Version must be an object");
    Version v;
    auto id = req_uuid(j, "id");
    CV_RETURN_IF_ERROR(id);
    v.id = *id;
    auto parents = j.find("parent_ids");
    if (parents == j.end() || !parents->is_array() || parents->size() > 2) return bad("parent_ids must be array (<=2)");
    for (const auto& p : *parents) {
        if (!p.is_string() || !Uuid::is_valid(p.get<std::string>())) return bad("invalid parent id");
        v.parent_ids.push_back(Uuid::parse(p.get<std::string>())->to_string());
    }
    auto br = req_uuid(j, "branch_id");
    CV_RETURN_IF_ERROR(br);
    v.branch_id = *br;
    auto op = opt_uuid(j, "operation_id");
    CV_RETURN_IF_ERROR(op);
    v.operation_id = *op;
    auto mf = opt_uuid(j, "manifest_id");
    CV_RETURN_IF_ERROR(mf);
    v.manifest_id = *mf;
    auto label = opt_str(j, "label");
    CV_RETURN_IF_ERROR(label);
    v.label = label->value_or("");
    auto lam = req_u64(j, "lamport");
    CV_RETURN_IF_ERROR(lam);
    v.lamport = *lam;
    auto ts = req_str(j, "created_at");
    CV_RETURN_IF_ERROR(ts);
    v.created_at = *ts;
    auto oh = opt_hash(j, "operation_hash");
    CV_RETURN_IF_ERROR(oh);
    v.operation_hash = *oh;
    auto vh = opt_hash(j, "version_hash");
    CV_RETURN_IF_ERROR(vh);
    v.version_hash = *vh;
    return v;
}

Result<Branch> branch_from_json(const Json& j) {
    if (!j.is_object()) return bad("Branch must be an object");
    Branch b;
    auto id = req_uuid(j, "id");
    CV_RETURN_IF_ERROR(id);
    b.id = *id;
    auto name = req_str(j, "name");
    CV_RETURN_IF_ERROR(name);
    if (name->empty() || name->size() > 128) return bad("branch name length must be 1..128");
    b.name = *name;
    auto head = req_uuid(j, "head_version_id");
    CV_RETURN_IF_ERROR(head);
    b.head_version_id = *head;
    auto base = opt_uuid(j, "base_version_id");
    CV_RETURN_IF_ERROR(base);
    b.base_version_id = *base;
    auto origin_s = req_str(j, "origin");
    CV_RETURN_IF_ERROR(origin_s);
    auto origin = branch_origin_from_string(*origin_s);
    CV_RETURN_IF_ERROR(origin);
    b.origin = *origin;
    auto ts = req_str(j, "created_at");
    CV_RETURN_IF_ERROR(ts);
    b.created_at = *ts;
    return b;
}

Result<Json> parse_json(std::string_view text) {
    auto j = Json::parse(text, nullptr, /*allow_exceptions=*/false);
    if (j.is_discarded()) return bad("malformed JSON");
    return j;
}

Json error_json(const Error& e) {
    return Json{{"error", {{"code", to_string(e.code)}, {"message", e.message}}}};
}

} // namespace chronovault
