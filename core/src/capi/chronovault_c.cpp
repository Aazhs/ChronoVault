// C ABI implementation (CV-06). Thin, exception-proof adapter over
// chronovault::Workspace: JSON in, JSON out, numeric status codes.

#include "chronovault/chronovault_c.h"

#include "chronovault/log.h"
#include "chronovault/sha256.h"
#include "chronovault/sync/queue_json.h"
#include "chronovault/workspace/workspace.h"
#include "chronovault/workspace/watcher.h"

#include <cstdlib>
#include <cstring>
#include <exception>
#include <memory>
#include <mutex>
#include <string>

using namespace chronovault;

struct cv_engine {
    explicit cv_engine(std::unique_ptr<Workspace> workspace) : ws(std::move(workspace)) {}
    std::unique_ptr<Workspace> ws;
    std::mutex capture_mu;
    std::unique_ptr<AutoCapture> capture;  // destroyed before ws
};

struct cv_cancel_token {
    CancelToken token;
};

namespace {

char* dup_string(const std::string& s) {
    char* p = static_cast<char*>(std::malloc(s.size() + 1));
    if (!p) return nullptr;
    std::memcpy(p, s.data(), s.size());
    p[s.size()] = '\0';
    return p;
}

void put(char** out, const Json& j) {
    if (out) *out = dup_string(j.dump());
}

cv_status fail(char** out, const Error& e) {
    put(out, error_json(e));
    return static_cast<cv_status>(e.code);
}

cv_status fail(char** out, ErrorCode code, std::string message) { return fail(out, Error{code, std::move(message)}); }

/// UTF-8 C string -> path (u8path is deprecated in C++20).
std::filesystem::path utf8_path(const char* s) {
    std::u8string u(reinterpret_cast<const char8_t*>(s));
    return std::filesystem::path(u);
}

/// path -> UTF-8 std::string with '/' separators.
std::string utf8_string(const std::filesystem::path& p) {
    auto u = p.generic_u8string();
    return std::string(u.begin(), u.end());
}

/// Runs `body` and converts any escaping exception into CV_ERR_INTERNAL.
template <typename F>
cv_status guarded(char** out, F&& body) noexcept {
    try {
        return body();
    } catch (const std::bad_alloc&) {
        return fail(out, ErrorCode::internal, "out of memory");
    } catch (const std::exception& e) {
        return fail(out, ErrorCode::internal, std::string("unexpected exception: ") + e.what());
    } catch (...) {
        return fail(out, ErrorCode::internal, "unexpected exception");
    }
}

#define CV_NEED_OUT(out)                                    \
    do {                                                    \
        if (!(out)) return CV_ERR_INVALID_ARGUMENT;         \
        *(out) = nullptr;                                   \
    } while (0)

#define CV_NEED_ENGINE(engine, out)                                                         \
    do {                                                                                    \
        if (!(engine) || !(engine)->ws) return fail(out, ErrorCode::invalid_argument, "engine is null"); \
    } while (0)

LongOpContext make_ctx(cv_cancel_token* cancel, cv_progress_fn progress, void* user_data) {
    LongOpContext ctx;
    ctx.cancel = cancel ? &cancel->token : nullptr;
    if (progress) {
        ctx.progress = [progress, user_data](std::string_view phase, std::uint64_t done, std::uint64_t total) {
            std::string p(phase);
            progress(user_data, p.c_str(), done, total);
        };
    }
    return ctx;
}

Json operation_with_stacks(const Operation& op, const StackState& stacks) {
    return Json{{"operation", to_json(op)}, {"stacks", to_json(stacks)}};
}

Json info_json(const Workspace& ws) {
    return Json{{"abi_version", CV_ABI_VERSION},
                {"workspace_id", ws.workspace_id()},
                {"device_id", ws.device_id()},
                {"workspace_root", utf8_string(ws.root())},
                {"state_dir", utf8_string(ws.state_dir())},
                {"root_version_id", root_version_id_for(ws.workspace_id())},
                {"head", ws.head_version_id()},
                {"version_count", ws.version_count()},
                {"pending_count", ws.sync_pending().size()}};
}

Json capture_json(const CaptureStatus& s) {
    Json j{{"running", s.running}, {"paused", s.paused}, {"pending", s.pending},
           {"captured", s.captured}, {"skipped", s.skipped}, {"errors", s.errors}};
    if (s.last_error) j["last_error"] = error_json(*s.last_error)["error"];
    return j;
}

Result<CaptureOptions> capture_options(const char* text) {
    CaptureOptions opts;
    if (!text) return opts;
    auto json = parse_json(text);
    CV_RETURN_IF_ERROR(json);
    if (!json->is_object()) return Error{ErrorCode::invalid_argument, "capture options must be an object"};
    for (const auto& [key, value] : json->items()) {
        if (key != "poll_interval_ms" && key != "debounce_ms" && key != "rescan_interval_ms" &&
            key != "max_files_per_poll" && key != "max_file_bytes") continue;
        if (!value.is_number_unsigned()) return Error{ErrorCode::invalid_argument, "expected unsigned capture option"};
        auto n = value.get<std::uint64_t>();
        if (key == "max_file_bytes") {
            opts.max_file_bytes = n;
        } else if (n > UINT32_MAX) {
            return Error{ErrorCode::invalid_argument, "capture option out of range"};
        } else if (key == "max_files_per_poll") {
            opts.max_files_per_poll = static_cast<std::size_t>(n);
        } else if (key == "poll_interval_ms") {
            opts.poll_interval = std::chrono::milliseconds(n);
        } else if (key == "debounce_ms") {
            opts.debounce = std::chrono::milliseconds(n);
        } else {
            opts.rescan_interval = std::chrono::milliseconds(n);
        }
    }
    CV_RETURN_IF_ERROR(opts.validate());
    return opts;
}

enum class CaptureAction { pause, resume, stop, status };

cv_status control_capture(cv_engine* engine, CaptureAction action, char** out) {
    CV_NEED_OUT(out);
    return guarded(out, [&] {
        CV_NEED_ENGINE(engine, out);
        std::lock_guard lock(engine->capture_mu);
        auto& capture = engine->capture;
        if (!capture && action != CaptureAction::status && action != CaptureAction::stop)
            return fail(out, ErrorCode::invalid_state, "capture has not started");
        if (action == CaptureAction::pause) capture->pause();
        if (capture && action == CaptureAction::stop) capture->request_stop();
        if (action == CaptureAction::resume) capture->resume();
        auto status = capture ? capture->status() : CaptureStatus{};
        if (action == CaptureAction::stop) {
            capture.reset();
            status.running = status.paused = false;
            status.pending = 0;
        }
        put(out, capture_json(status));
        return CV_OK;
    });
}

Json blob_info_json(const BlobInfo& info) {
    return Json{{"address", info.address}, {"key_id", info.key_id}, {"present", info.present}};
}

cv_status open_engine(const char* root, const char* state, const char* device, const char* workspace_id,
                      cv_engine** out_engine, char** out_json,
                      std::optional<std::span<const uint8_t>> key = std::nullopt) {
    if (!out_engine) return fail(out_json, ErrorCode::invalid_argument, "out_engine is null");
    *out_engine = nullptr;
    if (!root || !state || !device) return fail(out_json, ErrorCode::invalid_argument, "workspace_root, state_dir and device_id are required");
    WorkspaceOptions o;
    o.root = utf8_path(root);
    o.state_dir = utf8_path(state);
    o.device_id = device;
    if (workspace_id) o.workspace_id = workspace_id;
    auto ws = Workspace::open(o, key);
    if (!ws.ok()) return fail(out_json, ws.error());
    auto* e = new cv_engine{std::move(*ws)};
    *out_engine = e;
    if (out_json) {
        Json info = info_json(*e->ws);
        info["current_branch"] = e->ws->history_json()["current_branch"];
        put(out_json, info);
    }
    return CV_OK;
}

}  // namespace

extern "C" {

// ---- Library ----------------------------------------------------------------

CV_API int32_t cv_abi_version(void) { return CV_ABI_VERSION; }

CV_API const char* cv_status_name(cv_status status) {
    // to_string() returns views of string literals, so data() is NUL-terminated.
    auto name = to_string(static_cast<ErrorCode>(status));
    if (name == "internal" && status != CV_ERR_INTERNAL) return "unknown";
    return name.data();
}

CV_API void cv_string_free(char* str) { std::free(str); }

// ---- Cancellation -------------------------------------------------------------

CV_API cv_cancel_token* cv_cancel_token_new(void) {
    try {
        return new cv_cancel_token();
    } catch (...) {
        return nullptr;
    }
}
CV_API void cv_cancel_token_cancel(cv_cancel_token* token) {
    if (token) token->token.cancel();
}
CV_API void cv_cancel_token_free(cv_cancel_token* token) { delete token; }

// ---- Engine lifecycle -----------------------------------------------------------

CV_API cv_status cv_engine_open(const char* workspace_root, const char* state_dir, const char* device_id,
                                cv_engine** out_engine) {
    return guarded(nullptr, [&] { return open_engine(workspace_root, state_dir, device_id, nullptr, out_engine, nullptr); });
}

CV_API cv_status cv_engine_open_workspace(const char* workspace_root, const char* state_dir, const char* device_id,
                                          const char* workspace_id, cv_engine** out_engine, char** out_json) {
    if (out_json) *out_json = nullptr;
    return guarded(out_json, [&] {
        const char* ws = (workspace_id && *workspace_id) ? workspace_id : nullptr;
        return open_engine(workspace_root, state_dir, device_id, ws, out_engine, out_json);
    });
}

CV_API cv_status cv_engine_open_workspace_encrypted(
    const char* workspace_root, const char* state_dir, const char* device_id, const char* workspace_id,
    const uint8_t* key, uint32_t key_size, cv_engine** out_engine, char** out_json) {
    if (out_json) *out_json = nullptr;
    if (out_engine) *out_engine = nullptr;
    return guarded(out_json, [&] {
        if (!key || key_size != 32) return fail(out_json, ErrorCode::invalid_argument, "workspace key must be 32 bytes");
        return open_engine(workspace_root, state_dir, device_id, workspace_id, out_engine, out_json,
                           std::span<const uint8_t>(key, key_size));
    });
}

CV_API void cv_engine_close(cv_engine* engine) {
    try {
        delete engine;  // ~Workspace flushes the history checkpoint
    } catch (...) {
    }
}

CV_API cv_status cv_workspace_info(cv_engine* engine, char** out_json) {
    CV_NEED_OUT(out_json);
    return guarded(out_json, [&] {
        CV_NEED_ENGINE(engine, out_json);
        Json info = info_json(*engine->ws);
        info["current_branch"] = engine->ws->history_json()["current_branch"];
        put(out_json, info);
        return CV_OK;
    });
}

// ---- Operations / undo / redo -----------------------------------------------------

CV_API cv_status cv_execute(cv_engine* engine, const char* operation_json, char** out_json) {
    CV_NEED_OUT(out_json);
    return guarded(out_json, [&] {
        CV_NEED_ENGINE(engine, out_json);
        if (!operation_json) return fail(out_json, ErrorCode::invalid_argument, "operation_json is null");
        auto j = parse_json(operation_json);
        if (!j.ok()) return fail(out_json, j.error());
        auto req = operation_request_from_json(*j);
        if (!req.ok()) return fail(out_json, req.error());
        auto op = engine->ws->execute(*req);
        if (!op.ok()) return fail(out_json, op.error());
        put(out_json, operation_with_stacks(*op, engine->ws->stack_state()));
        return CV_OK;
    });
}

CV_API cv_status cv_undo(cv_engine* engine, char** out_json) {
    CV_NEED_OUT(out_json);
    return guarded(out_json, [&] {
        CV_NEED_ENGINE(engine, out_json);
        auto op = engine->ws->undo();
        if (!op.ok()) return fail(out_json, op.error());
        put(out_json, operation_with_stacks(*op, engine->ws->stack_state()));
        return CV_OK;
    });
}

CV_API cv_status cv_redo(cv_engine* engine, char** out_json) {
    CV_NEED_OUT(out_json);
    return guarded(out_json, [&] {
        CV_NEED_ENGINE(engine, out_json);
        auto op = engine->ws->redo();
        if (!op.ok()) return fail(out_json, op.error());
        put(out_json, operation_with_stacks(*op, engine->ws->stack_state()));
        return CV_OK;
    });
}

CV_API cv_status cv_stack_state(cv_engine* engine, char** out_json) {
    CV_NEED_OUT(out_json);
    return guarded(out_json, [&] {
        CV_NEED_ENGINE(engine, out_json);
        put(out_json, to_json(engine->ws->stack_state()));
        return CV_OK;
    });
}

// ---- Version graph -------------------------------------------------------------------

CV_API cv_status cv_history(cv_engine* engine, char** out_json) {
    CV_NEED_OUT(out_json);
    return guarded(out_json, [&] {
        CV_NEED_ENGINE(engine, out_json);
        put(out_json, engine->ws->history_json());
        return CV_OK;
    });
}

CV_API cv_status cv_branch_create(cv_engine* engine, const char* name, const char* from_version_id, char** out_json) {
    CV_NEED_OUT(out_json);
    return guarded(out_json, [&] {
        CV_NEED_ENGINE(engine, out_json);
        if (!name) return fail(out_json, ErrorCode::invalid_argument, "name is null");
        auto b = engine->ws->create_branch(name, from_version_id ? from_version_id : "");
        if (!b.ok()) return fail(out_json, b.error());
        put(out_json, to_json(*b));
        return CV_OK;
    });
}

CV_API cv_status cv_checkout(cv_engine* engine, const char* version_id, cv_cancel_token* cancel,
                             cv_progress_fn progress, void* user_data, char** out_json) {
    CV_NEED_OUT(out_json);
    return guarded(out_json, [&] {
        CV_NEED_ENGINE(engine, out_json);
        if (!version_id) return fail(out_json, ErrorCode::invalid_argument, "version_id is null");
        auto head = engine->ws->checkout(version_id, make_ctx(cancel, progress, user_data));
        if (!head.ok()) return fail(out_json, head.error());
        put(out_json, Json{{"head", *head}});
        return CV_OK;
    });
}

CV_API cv_status cv_compare(cv_engine* engine, const char* version_a, const char* version_b, char** out_json) {
    CV_NEED_OUT(out_json);
    return guarded(out_json, [&] {
        CV_NEED_ENGINE(engine, out_json);
        if (!version_a || !version_b) return fail(out_json, ErrorCode::invalid_argument, "version ids are required");
        auto cmp = engine->ws->compare(version_a, version_b);
        if (!cmp.ok()) return fail(out_json, cmp.error());
        put(out_json, *cmp);
        return CV_OK;
    });
}

CV_API cv_status cv_restore(cv_engine* engine, const char* version_id, const char* path, cv_cancel_token* cancel,
                            cv_progress_fn progress, void* user_data, char** out_json) {
    CV_NEED_OUT(out_json);
    return guarded(out_json, [&] {
        CV_NEED_ENGINE(engine, out_json);
        if (!version_id) return fail(out_json, ErrorCode::invalid_argument, "version_id is null");
        std::optional<std::string> p;
        if (path) p = std::string(path);
        auto r = engine->ws->restore(version_id, p, make_ctx(cancel, progress, user_data));
        if (!r.ok()) return fail(out_json, r.error());
        Json all = Json::array();
        for (const auto& op : r->operations) all.push_back(to_json(op));
        put(out_json, Json{{"operation", to_json(r->operations.back())}, {"operations", std::move(all)}});
        return CV_OK;
    });
}

// ---- Snapshots -------------------------------------------------------------------------

CV_API cv_status cv_snapshot(cv_engine* engine, cv_cancel_token* cancel, cv_progress_fn progress, void* user_data,
                             char** out_json) {
    CV_NEED_OUT(out_json);
    return guarded(out_json, [&] {
        CV_NEED_ENGINE(engine, out_json);
        auto m = engine->ws->snapshot(make_ctx(cancel, progress, user_data));
        if (!m.ok()) return fail(out_json, m.error());
        put(out_json, manifest_to_json(*m));
        return CV_OK;
    });
}

// ---- Automatic capture --------------------------------------------------------

CV_API cv_status cv_capture_start(cv_engine* engine, const char* options_json, char** out_json) {
    CV_NEED_OUT(out_json);
    return guarded(out_json, [&] {
        CV_NEED_ENGINE(engine, out_json);
        auto options = capture_options(options_json);
        if (!options.ok()) return fail(out_json, options.error());
        std::lock_guard lock(engine->capture_mu);
        if (engine->capture) return fail(out_json, ErrorCode::invalid_state, "capture already started");
        auto capture = std::make_unique<AutoCapture>(*engine->ws, *options);
        auto st = capture->start();
        if (!st.ok()) return fail(out_json, st.error());
        engine->capture = std::move(capture);
        put(out_json, capture_json(engine->capture->status()));
        return CV_OK;
    });
}

CV_API cv_status cv_capture_pause(cv_engine* engine, char** out_json) {
    return control_capture(engine, CaptureAction::pause, out_json);
}
CV_API cv_status cv_capture_resume(cv_engine* engine, char** out_json) {
    return control_capture(engine, CaptureAction::resume, out_json);
}
CV_API cv_status cv_capture_stop(cv_engine* engine, char** out_json) {
    return control_capture(engine, CaptureAction::stop, out_json);
}
CV_API cv_status cv_capture_status(cv_engine* engine, char** out_json) {
    return control_capture(engine, CaptureAction::status, out_json);
}

// ---- Blob transfer ------------------------------------------------------------

CV_API cv_status cv_blob_info(cv_engine* engine, const char* hash, char** out_json) {
    CV_NEED_OUT(out_json);
    return guarded(out_json, [&] {
        CV_NEED_ENGINE(engine, out_json);
        if (!hash) return fail(out_json, ErrorCode::invalid_argument, "hash is null");
        auto info = engine->ws->blob_info(hash);
        if (!info.ok()) return fail(out_json, info.error());
        put(out_json, blob_info_json(*info));
        return CV_OK;
    });
}

CV_API cv_status cv_blob_export(cv_engine* engine, const char* hash, char** out_json) {
    CV_NEED_OUT(out_json);
    return guarded(out_json, [&] {
        CV_NEED_ENGINE(engine, out_json);
        if (!hash) return fail(out_json, ErrorCode::invalid_argument, "hash is null");
        auto blob = engine->ws->export_blob(hash);
        if (!blob.ok()) return fail(out_json, blob.error());
        auto info = engine->ws->blob_info(hash);
        if (!info.ok()) return fail(out_json, info.error());
        auto result = blob_info_json(*info);
        result["blob_base64"] = base64_encode(to_string(*blob));
        put(out_json, result);
        return CV_OK;
    });
}

CV_API cv_status cv_blob_import(cv_engine* engine, const char* hash, const char* blob_base64, char** out_json) {
    CV_NEED_OUT(out_json);
    return guarded(out_json, [&] {
        CV_NEED_ENGINE(engine, out_json);
        if (!hash || !blob_base64) return fail(out_json, ErrorCode::invalid_argument, "hash and blob_base64 are required");
        auto info = engine->ws->blob_info(hash);
        if (!info.ok()) return fail(out_json, info.error());
        auto blob = base64_decode(blob_base64);
        if (!blob.ok()) return fail(out_json, blob.error());
        auto st = engine->ws->import_blob(hash, to_bytes(*blob));
        if (!st.ok()) return fail(out_json, st.error());
        info->present = true;
        put(out_json, blob_info_json(*info));
        return CV_OK;
    });
}

// ---- Sync ------------------------------------------------------------------------------

CV_API cv_status cv_sync_pending(cv_engine* engine, char** out_json) {
    CV_NEED_OUT(out_json);
    return guarded(out_json, [&] {
        CV_NEED_ENGINE(engine, out_json);
        DeltaStats stats;
        auto result = sync::pending_json(engine->ws->sync_pending(&stats));
        result["delta_stats"] = to_json(stats);
        put(out_json, result);
        return CV_OK;
    });
}

CV_API cv_status cv_sync_ack(cv_engine* engine, const char* ids_json, char** out_json) {
    CV_NEED_OUT(out_json);
    return guarded(out_json, [&] {
        CV_NEED_ENGINE(engine, out_json);
        if (!ids_json) return fail(out_json, ErrorCode::invalid_argument, "ids_json is null");
        auto j = parse_json(ids_json);
        if (!j.ok()) return fail(out_json, j.error());
        const Json* list = &*j;
        std::optional<std::unordered_set<std::string>> uploaded;
        if (j->is_object() && j->contains("ids") && j->contains("uploaded_hashes")) {
            list = &j->at("ids");
            const auto& hashes = j->at("uploaded_hashes");
            if (!hashes.is_array()) return fail(out_json, ErrorCode::invalid_argument, "uploaded_hashes must be an array");
            uploaded.emplace();
            for (const auto& h : hashes) {
                if (!h.is_string() || !is_valid_content_hash(h.get_ref<const std::string&>()))
                    return fail(out_json, ErrorCode::invalid_argument, "invalid uploaded content hash");
                uploaded->insert(h.get<std::string>());
            }
        }
        if (!list->is_array()) return fail(out_json, ErrorCode::invalid_argument, "expected an array of ids");
        std::vector<std::string> ids;
        for (const auto& id : *list) {
            if (!id.is_string()) return fail(out_json, ErrorCode::invalid_argument, "ids_json must contain strings");
            ids.push_back(id.get<std::string>());
        }
        DeltaStats stats;
        auto n = engine->ws->sync_ack(ids, &stats, uploaded ? &*uploaded : nullptr);
        if (!n.ok()) return fail(out_json, n.error());
        put(out_json, Json{{"acked", *n}, {"delta_stats", to_json(stats)}});
        return CV_OK;
    });
}

CV_API cv_status cv_sync_import(cv_engine* engine, const char* operations_json, char** out_json) {
    CV_NEED_OUT(out_json);
    return guarded(out_json, [&] {
        CV_NEED_ENGINE(engine, out_json);
        if (!operations_json) return fail(out_json, ErrorCode::invalid_argument, "operations_json is null");
        auto j = parse_json(operations_json);
        if (!j.ok()) return fail(out_json, j.error());
        if (!j->is_array()) return fail(out_json, ErrorCode::invalid_argument, "operations_json must be an array");
        std::vector<Operation> ops;
        for (const auto& oj : *j) {
            auto op = operation_from_json(oj);
            if (!op.ok()) return fail(out_json, op.error());
            ops.push_back(std::move(*op));
        }
        auto r = engine->ws->sync_import(std::move(ops));
        if (!r.ok()) return fail(out_json, r.error());
        put(out_json, sync::to_json(*r));
        return CV_OK;
    });
}

// ---- Integrity ----------------------------------------------------------------------------

CV_API cv_status cv_verify(cv_engine* engine, char** out_json) {
    CV_NEED_OUT(out_json);
    return guarded(out_json, [&] {
        CV_NEED_ENGINE(engine, out_json);
        auto r = engine->ws->verify();
        if (!r.ok()) return fail(out_json, r.error());
        put(out_json, Json{{"ok", true}, {"versions", r->versions}, {"operations", r->operations}});
        return CV_OK;
    });
}

// ---- Diagnostics ---------------------------------------------------------------------------

CV_API void cv_set_log_sink(cv_log_fn sink, void* user_data, int32_t min_level) {
    try {
        if (!sink) {
            log::set_sink(nullptr);
            log::set_min_level(log::Level::off);
            return;
        }
        log::set_sink([sink, user_data](log::Level level, std::string_view component, std::string_view message) {
            std::string c(component), m(message);
            sink(user_data, static_cast<int32_t>(level), c.c_str(), m.c_str());
        });
        if (min_level < 0) min_level = 0;
        if (min_level > 5) min_level = 5;
        log::set_min_level(static_cast<log::Level>(min_level));
    } catch (...) {
    }
}

}  // extern "C"
