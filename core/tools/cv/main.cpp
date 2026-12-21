// cv: ChronoVault command-line tool (CV-17).
//
// Uses ONLY the public C ABI (chronovault_c.h) through the shared library,
// exactly like the Flutter app, so it doubles as the ABI's end-to-end test
// harness and as a demo tool. See docs/cli.md.

#include "chronovault/chronovault_c.h"

#include <nlohmann/json.hpp>

#include <algorithm>
#include <atomic>
#include <cctype>
#include <csignal>
#include <cstdio>
#include <filesystem>
#include <fstream>
#include <iostream>
#include <map>
#include <optional>
#include <random>
#include <set>
#include <sstream>
#include <string>
#include <vector>

namespace fs = std::filesystem;
using Json = nlohmann::json;

namespace {

constexpr int kUsageError = 64;
constexpr const char* kStateDirName = ".chronovault";

const char* kUsage = R"(usage: cv [-C <workspace>] [--json] <command> [args]

Commands:
  init [--workspace-id <uuid>]        start tracking the folder (existing files are recorded)
  status                              head, branch, undo/redo and sync queue
  exec create|edit <path> (--text <s> | --file <f>)
  exec rename|move <path> <new-path>
  exec delete <path>                  record a file operation
  undo | redo                         recorded as new operations, never destructive
  log                                 versions, newest first
  branch [<name> [--from <rev>]]      list branches, or create one (does not switch)
  checkout <rev>                      restore the workspace to a version and move head
  diff <rev-a> [<rev-b>]              line diff between versions (rev-b defaults to HEAD)
  restore <rev> [<path>]              bring a file (or everything) back as it was in <rev>
  snapshot                            chunked, deduplicated manifest of the workspace
  sync --mock <server-dir>            push/pull through a folder acting as the sync server
  verify                              check the history and its tamper-evident hash chain
  info                                raw workspace info

<rev> is HEAD, a branch name, or a version id (any unique prefix of 4+ characters),
optionally followed by ~<n> to step back n versions (HEAD~1, main~3).
--json prints the C ABI's JSON result instead of the human-readable form.
)";

// ---- small utilities ---------------------------------------------------------

std::atomic<cv_cancel_token*> g_cancel{nullptr};

extern "C" void on_sigint(int) {
    if (auto* t = g_cancel.load()) cv_cancel_token_cancel(t);
}

struct Failure {
    int code;
    std::string message;
};

std::string short_id(const std::string& id) { return id.substr(0, 8); }

/// The C ABI takes UTF-8. On Windows path::string() is the ANSI code page,
/// which mangles non-ASCII folder names, so convert explicitly.
std::string utf8(const fs::path& p) {
    auto u = p.u8string();
    return std::string(reinterpret_cast<const char*>(u.data()), u.size());  // same bytes, no char8_t->char conversion
}

std::string new_uuid() {
    std::random_device rd;
    std::mt19937_64 rng((static_cast<std::uint64_t>(rd()) << 32) ^ rd());
    unsigned char b[16];
    for (auto& x : b) x = static_cast<unsigned char>(rng());
    b[6] = static_cast<unsigned char>((b[6] & 0x0F) | 0x40);
    b[8] = static_cast<unsigned char>((b[8] & 0x3F) | 0x80);
    static const char* hex = "0123456789abcdef";
    std::string s;
    for (int i = 0; i < 16; ++i) {
        if (i == 4 || i == 6 || i == 8 || i == 10) s += '-';
        s += hex[b[i] >> 4];
        s += hex[b[i] & 15];
    }
    return s;
}

std::string read_all(const fs::path& p) {
    std::ifstream in(p, std::ios::binary);
    if (!in) throw Failure{CV_ERR_IO, "cannot read " + p.string()};
    std::ostringstream ss;
    ss << in.rdbuf();
    return ss.str();
}

void write_all(const fs::path& p, const std::string& s) {
    std::ofstream out(p, std::ios::binary | std::ios::trunc);
    if (!(out << s)) throw Failure{CV_ERR_IO, "cannot write " + p.string()};
}

std::string base64(const std::string& in) {
    static const char* t = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";
    std::string out;
    std::size_t i = 0;
    for (; i + 2 < in.size(); i += 3) {
        unsigned v = static_cast<unsigned char>(in[i]) << 16 | static_cast<unsigned char>(in[i + 1]) << 8 |
                     static_cast<unsigned char>(in[i + 2]);
        out += {t[v >> 18], t[(v >> 12) & 63], t[(v >> 6) & 63], t[v & 63]};
    }
    if (i + 1 == in.size()) {
        unsigned v = static_cast<unsigned char>(in[i]) << 16;
        out += {t[v >> 18], t[(v >> 12) & 63], '=', '='};
    } else if (i + 2 == in.size()) {
        unsigned v = static_cast<unsigned char>(in[i]) << 16 | static_cast<unsigned char>(in[i + 1]) << 8;
        out += {t[v >> 18], t[(v >> 12) & 63], t[(v >> 6) & 63], '='};
    }
    return out;
}

/// Calls an ABI function that yields a JSON string; throws Failure on error.
template <typename F>
Json abi(F&& f) {
    char* out = nullptr;
    cv_status st = f(&out);
    Json j;
    if (out) {
        j = Json::parse(out, nullptr, /*allow_exceptions=*/false);
        cv_string_free(out);
    }
    if (st != CV_OK) {
        std::string msg = j.is_object() && j.contains("error") ? j["error"].value("message", "") : "";
        throw Failure{st, std::string(cv_status_name(st)) + (msg.empty() ? "" : ": " + msg)};
    }
    return j;
}

// ---- engine session ----------------------------------------------------------------

struct Session {
    fs::path root;
    fs::path state;
    cv_engine* engine = nullptr;
    cv_cancel_token* cancel = nullptr;

    ~Session() {
        g_cancel.store(nullptr);
        cv_cancel_token_free(cancel);
        cv_engine_close(engine);
    }

    Json open(const std::string& workspace_id) {
        fs::create_directories(state);
        fs::path dev_file = state / "device_id";
        std::string device;
        if (fs::exists(dev_file)) {
            device = read_all(dev_file);
            device.erase(std::remove_if(device.begin(), device.end(), [](char c) { return std::isspace(static_cast<unsigned char>(c)); }),
                         device.end());
        } else {
            device = new_uuid();
            write_all(dev_file, device + "\n");
        }
        std::string r = utf8(root), s = utf8(state);
        Json info = abi([&](char** o) {
            return cv_engine_open_workspace(r.c_str(), s.c_str(), device.c_str(),
                                            workspace_id.empty() ? nullptr : workspace_id.c_str(), &engine, o);
        });
        cancel = cv_cancel_token_new();
        g_cancel.store(cancel);
        std::signal(SIGINT, on_sigint);
        return info;
    }
};

// ---- revisions ---------------------------------------------------------------------

std::string resolve_rev_base(const Json& hist, const std::string& rev);

std::string resolve_rev(const Json& hist, const std::string& rev_in) {
    // <base>~<n>: n first-parent steps back from base.
    std::string rev = rev_in;
    std::size_t back = 0;
    if (auto t = rev.find('~'); t != std::string::npos) {
        std::string n = rev.substr(t + 1);
        if (n.empty()) n = "1";
        if (!std::all_of(n.begin(), n.end(), [](unsigned char c) { return std::isdigit(c); }))
            throw Failure{CV_ERR_INVALID_ARGUMENT, "bad revision '" + rev_in + "'"};
        back = std::stoul(n);
        rev = rev.substr(0, t);
    }
    std::string id = resolve_rev_base(hist, rev);
    for (std::size_t k = 0; k < back; ++k) {
        bool moved = false;
        for (const auto& v : hist["versions"]) {
            if (v["id"] == id && !v["parent_ids"].empty()) {
                id = v["parent_ids"][0];
                moved = true;
                break;
            }
        }
        if (!moved) throw Failure{CV_ERR_NOT_FOUND, "'" + rev_in + "' goes past the first version"};
    }
    return id;
}

std::string resolve_rev_base(const Json& hist, const std::string& rev) {
    if (rev == "HEAD" || rev == "head") return hist["head"];
    for (const auto& b : hist["branches"])
        if (b["name"] == rev) return b["head_version_id"];
    std::string lower = rev;
    std::transform(lower.begin(), lower.end(), lower.begin(), [](unsigned char c) { return std::tolower(c); });
    if (lower.size() < 4) throw Failure{CV_ERR_INVALID_ARGUMENT, "revision '" + rev + "' is too short (use 4+ characters)"};
    std::vector<std::string> hits;
    for (const auto& v : hist["versions"]) {
        std::string id = v["id"];
        if (id.rfind(lower, 0) == 0) hits.push_back(id);
    }
    if (hits.empty()) throw Failure{CV_ERR_NOT_FOUND, "unknown revision '" + rev + "'"};
    if (hits.size() > 1) throw Failure{CV_ERR_INVALID_ARGUMENT, "revision '" + rev + "' is ambiguous"};
    return hits.front();
}

std::string branch_name(const Json& hist, const std::string& id) {
    for (const auto& b : hist["branches"])
        if (b["id"] == id) return b["name"];
    return short_id(id);
}

// ---- printing ----------------------------------------------------------------------

void print_operation(const std::string& verb, const Json& op) {
    std::cout << verb << ' ' << op["kind"].get<std::string>() << ' ' << op["path"].get<std::string>();
    if (op.contains("new_path")) std::cout << " -> " << op["new_path"].get<std::string>();
    std::cout << "  (version " << short_id(op["version_id"]) << ")\n";
}

void print_diff(const Json& cmp) {
    if (cmp["files"].empty()) {
        std::cout << "no differences\n";
        return;
    }
    for (const auto& f : cmp["files"]) {
        std::string status = f["status"];
        std::string path = f["path"];
        std::string old_path = f.value("old_path", path);
        if (status == "unchanged") continue;
        std::cout << "diff " << (status == "renamed" ? old_path + " -> " + path : path) << " (" << status << ")\n";
        if (f.value("is_binary", false)) {
            std::cout << "  binary content differs\n";
            continue;
        }
        if (!f.contains("hunks")) continue;
        std::cout << "--- " << (status == "added" ? "/dev/null" : "a/" + old_path) << "\n";
        std::cout << "+++ " << (status == "removed" ? "/dev/null" : "b/" + path) << "\n";
        for (const auto& h : f["hunks"]) {
            std::cout << "@@ -" << h["old_start"] << ',' << h["old_lines"] << " +" << h["new_start"] << ','
                      << h["new_lines"] << " @@\n";
            for (const auto& l : h["lines"]) std::cout << l.get<std::string>() << "\n";
        }
    }
}

// ---- mock sync server --------------------------------------------------------------

/// A folder acting as the sync server: an append-only operations.jsonl deduped
/// by idempotency key. Driven only through cv_sync_pending/ack/import, i.e.
/// the same calls the Flutter + Supabase client makes.
Json mock_sync(Session& s, const fs::path& server) {
    fs::create_directories(server);
    fs::path log = server / "operations.jsonl";
    std::vector<Json> remote;
    std::set<std::string> keys;
    if (fs::exists(log)) {
        std::istringstream lines(read_all(log));
        std::string line;
        while (std::getline(lines, line)) {
            if (line.empty()) continue;
            Json op = Json::parse(line, nullptr, false);
            if (op.is_discarded()) throw Failure{CV_ERR_SERIALIZATION, "corrupt line in " + log.string()};
            keys.insert(op.value("idempotency_key", ""));
            remote.push_back(std::move(op));
        }
    }
    Json pending = abi([&](char** o) { return cv_sync_pending(s.engine, o); });
    Json acked = Json::array();
    std::size_t pushed = 0;
    {
        std::ofstream out(log, std::ios::binary | std::ios::app);
        for (const auto& q : pending["pending"]) {
            const Json& op = q["operation"];
            if (keys.insert(op["idempotency_key"].get<std::string>()).second) {
                out << op.dump() << "\n";
                remote.push_back(op);
                ++pushed;
            }
            acked.push_back(op["id"]);  // accepted or duplicate: both are acknowledged
        }
        if (!out) throw Failure{CV_ERR_IO, "cannot append to " + log.string()};
    }
    std::string ids = acked.dump();
    abi([&](char** o) { return cv_sync_ack(s.engine, ids.c_str(), o); });
    std::string all = Json(remote).dump();
    Json imported = abi([&](char** o) { return cv_sync_import(s.engine, all.c_str(), o); });
    return Json{{"pushed", pushed}, {"acked", acked.size()}, {"server_operations", remote.size()}, {"import", imported}};
}

// ---- commands ----------------------------------------------------------------------

struct Args {
    std::vector<std::string> v;
    std::size_t i = 0;
    bool more() const { return i < v.size(); }
    std::string next(const char* what) {
        if (!more()) throw Failure{kUsageError, std::string("missing ") + what};
        return v[i++];
    }
    std::optional<std::string> option(const std::string& name) {
        auto it = std::find(v.begin() + static_cast<long>(i), v.end(), name);
        if (it == v.end()) return std::nullopt;
        if (it + 1 == v.end()) throw Failure{kUsageError, "missing value for " + name};
        std::string val = *(it + 1);
        v.erase(it, it + 2);
        return val;
    }
    void done() const {
        if (more()) throw Failure{kUsageError, "unexpected argument '" + v[i] + "'"};
    }
};

int run(const fs::path& root, bool json, Args& a) {
    const std::string cmd = a.next("command");
    Session s;
    s.root = root;
    s.state = root / kStateDirName;
    auto out = [&](const Json& j) {
        std::cout << j.dump(2) << "\n";
    };

    static const std::set<std::string> known = {"help", "--help", "-h", "init", "info", "status", "exec", "undo",
                                                "redo", "log", "branch", "checkout", "diff", "restore",
                                                "snapshot", "sync", "verify"};
    if (!known.count(cmd)) throw Failure{kUsageError, "unknown command '" + cmd + "' (see 'cv help')"};
    if (cmd == "help" || cmd == "--help" || cmd == "-h") {
        std::cout << kUsage;
        return 0;
    }
    if (cmd == "init") {
        auto ws = a.option("--workspace-id");
        a.done();
        bool existed = fs::exists(s.state / "config.json");
        Json info = s.open(ws.value_or(""));
        if (json) return out(info), 0;
        std::size_t adopted = info["version_count"].get<std::size_t>() - 1;
        if (existed) std::cout << "Already initialized: workspace " << info["workspace_id"].get<std::string>() << "\n";
        else
            std::cout << "Initialized ChronoVault workspace " << info["workspace_id"].get<std::string>() << " in "
                      << info["workspace_root"].get<std::string>() << " (" << adopted << " existing file"
                      << (adopted == 1 ? "" : "s") << " recorded)\n";
        return 0;
    }
    if (!fs::exists(s.state / "config.json"))
        throw Failure{CV_ERR_NOT_FOUND, "not a ChronoVault workspace (run 'cv init' in " + utf8(root) + ")"};
    s.open("");

    if (cmd == "info") {
        a.done();
        out(abi([&](char** o) { return cv_workspace_info(s.engine, o); }));
        return 0;
    }
    if (cmd == "status") {
        a.done();
        Json info = abi([&](char** o) { return cv_workspace_info(s.engine, o); });
        Json stacks = abi([&](char** o) { return cv_stack_state(s.engine, o); });
        Json hist = abi([&](char** o) { return cv_history(s.engine, o); });
        if (json) return out(Json{{"info", info}, {"stacks", stacks}}), 0;
        bool detached = true;
        for (const auto& b : hist["branches"])
            if (b["id"] == hist["current_branch"] && b["head_version_id"] == hist["head"]) detached = false;
        std::cout << "workspace  " << info["workspace_id"].get<std::string>() << "\n"
                  << "device     " << info["device_id"].get<std::string>() << "\n"
                  << "head       " << short_id(hist["head"]) << " on " << branch_name(hist, hist["current_branch"])
                  << (detached ? " (detached: committing here starts a new branch)" : "") << "\n"
                  << "versions   " << info["version_count"] << "\n"
                  << "undo/redo  " << stacks["undo"].size() << " / " << stacks["redo"].size() << "\n"
                  << "to sync    " << info["pending_count"] << " operation(s)\n";
        return 0;
    }
    if (cmd == "exec") {
        std::string kind = a.next("operation kind");
        auto text = a.option("--text");
        auto file = a.option("--file");
        Json req{{"kind", kind}, {"path", a.next("path")}};
        if (kind == "create" || kind == "edit") {
            if (!text && !file) throw Failure{kUsageError, kind + " needs --text <s> or --file <f>"};
            req["content_base64"] = base64(text ? *text : read_all(*file));
        } else if (kind == "rename" || kind == "move") {
            req["new_path"] = a.next("new path");
        } else if (kind != "delete") {
            throw Failure{kUsageError, "unknown operation kind '" + kind + "'"};
        }
        a.done();
        std::string r = req.dump();
        Json res = abi([&](char** o) { return cv_execute(s.engine, r.c_str(), o); });
        if (json) return out(res), 0;
        print_operation("recorded", res["operation"]);
        return 0;
    }
    if (cmd == "undo" || cmd == "redo") {
        a.done();
        Json res = abi([&](char** o) { return cmd == "undo" ? cv_undo(s.engine, o) : cv_redo(s.engine, o); });
        if (json) return out(res), 0;
        print_operation(cmd == "undo" ? "undo: recorded" : "redo: recorded", res["operation"]);
        return 0;
    }
    if (cmd == "log") {
        a.done();
        Json hist = abi([&](char** o) { return cv_history(s.engine, o); });
        if (json) return out(hist), 0;
        std::vector<Json> versions(hist["versions"].begin(), hist["versions"].end());
        std::sort(versions.begin(), versions.end(), [](const Json& x, const Json& y) {
            return x["lamport"].get<std::uint64_t>() > y["lamport"].get<std::uint64_t>();
        });
        std::map<std::string, std::vector<std::string>> heads;
        for (const auto& b : hist["branches"]) heads[b["head_version_id"]].push_back(b["name"]);
        const std::string head = hist["head"];
        for (const auto& v : versions) {
            std::string id = v["id"];
            std::cout << (id == head ? "* " : "  ") << short_id(id);
            std::string refs;
            if (id == head) refs += "HEAD";
            for (const auto& n : heads[id]) refs += (refs.empty() ? "" : ", ") + n;
            if (!refs.empty()) std::cout << " (" << refs << ")";
            std::cout << "  " << v.value("label", std::string()) << "  " << v["created_at"].get<std::string>() << "\n";
        }
        return 0;
    }
    if (cmd == "branch") {
        if (!a.more()) {
            Json hist = abi([&](char** o) { return cv_history(s.engine, o); });
            if (json) return out(hist["branches"]), 0;
            for (const auto& b : hist["branches"]) {
                std::cout << (b["id"] == hist["current_branch"] ? "* " : "  ") << b["name"].get<std::string>() << "  "
                          << short_id(b["head_version_id"]);
                if (b["origin"] == "conflict") std::cout << "  [conflict]";
                std::cout << "\n";
            }
            return 0;
        }
        auto from = a.option("--from");
        std::string name = a.next("branch name");
        a.done();
        std::string from_id;
        if (from) {
            Json hist = abi([&](char** o) { return cv_history(s.engine, o); });
            from_id = resolve_rev(hist, *from);
        }
        Json b = abi([&](char** o) {
            return cv_branch_create(s.engine, name.c_str(), from_id.empty() ? nullptr : from_id.c_str(), o);
        });
        if (json) return out(b), 0;
        std::cout << "created branch " << b["name"].get<std::string>() << " at " << short_id(b["head_version_id"])
                  << " (use 'cv checkout " << b["name"].get<std::string>() << "' to switch)\n";
        return 0;
    }
    if (cmd == "checkout") {
        std::string rev = a.next("revision");
        a.done();
        Json hist = abi([&](char** o) { return cv_history(s.engine, o); });
        std::string id = resolve_rev(hist, rev);
        Json res = abi([&](char** o) { return cv_checkout(s.engine, id.c_str(), s.cancel, nullptr, nullptr, o); });
        if (json) return out(res), 0;
        std::cout << "HEAD is now " << short_id(res["head"]) << "\n";
        return 0;
    }
    if (cmd == "diff") {
        std::string ra = a.next("revision");
        std::string rb = a.more() ? a.next("revision") : "HEAD";
        a.done();
        Json hist = abi([&](char** o) { return cv_history(s.engine, o); });
        std::string ia = resolve_rev(hist, ra), ib = resolve_rev(hist, rb);
        Json cmp = abi([&](char** o) { return cv_compare(s.engine, ia.c_str(), ib.c_str(), o); });
        if (json) return out(cmp), 0;
        print_diff(cmp);
        return 0;
    }
    if (cmd == "restore") {
        std::string rev = a.next("revision");
        std::optional<std::string> path;
        if (a.more()) path = a.next("path");
        a.done();
        Json hist = abi([&](char** o) { return cv_history(s.engine, o); });
        std::string id = resolve_rev(hist, rev);
        Json res = abi([&](char** o) {
            return cv_restore(s.engine, id.c_str(), path ? path->c_str() : nullptr, s.cancel, nullptr, nullptr, o);
        });
        if (json) return out(res), 0;
        for (const auto& op : res["operations"]) print_operation("restored:", op);
        return 0;
    }
    if (cmd == "snapshot") {
        a.done();
        Json m = abi([&](char** o) { return cv_snapshot(s.engine, s.cancel, nullptr, nullptr, o); });
        if (json) return out(m), 0;
        std::size_t chunks = 0;
        for (const auto& e : m["entries"]) chunks += e["chunks"].size();
        std::cout << "snapshot " << short_id(m["id"]) << ": " << m["entries"].size() << " file(s), "
                  << m["total_size"] << " bytes in " << chunks << " chunk(s), manifest "
                  << m["manifest_hash"].get<std::string>().substr(0, 19) << "...\n";
        return 0;
    }
    if (cmd == "sync") {
        auto server = a.option("--mock");
        a.done();
        if (!server) throw Failure{kUsageError, "only 'cv sync --mock <server-dir>' is supported (Supabase sync is the app's job)"};
        Json r = mock_sync(s, *server);
        if (json) return out(r), 0;
        std::cout << "pushed " << r["pushed"] << ", imported " << r["import"]["imported"] << ", skipped "
                  << r["import"]["skipped"] << "\n";
        for (const auto& b : r["import"]["conflict_branches"])
            std::cout << "divergent history kept on branch " << b["name"].get<std::string>() << "\n";
        return 0;
    }
    if (cmd == "verify") {
        a.done();
        Json r = abi([&](char** o) { return cv_verify(s.engine, o); });
        if (json) return out(r), 0;
        std::cout << "history OK: " << r["versions"] << " versions, " << r["operations"]
                  << " operations, hash chain intact\n";
        return 0;
    }
    throw Failure{kUsageError, "unknown command '" + cmd + "' (see 'cv help')"};
}

}  // namespace

int main(int argc, char** argv) {
    Args args;
    fs::path root = fs::current_path();
    bool json = false;
    for (int k = 1; k < argc; ++k) {
        std::string s = argv[k];
        if (args.v.empty() && s == "-C" && k + 1 < argc) {
            root = argv[++k];
        } else if (args.v.empty() && s == "--json") {
            json = true;
        } else if (args.v.empty() && (s == "--version" || s == "-V")) {
            std::cout << "cv (ChronoVault) ABI " << cv_abi_version() << "\n";
            return 0;
        } else {
            args.v.push_back(s);
        }
    }
    if (args.v.empty()) {
        std::cerr << kUsage;
        return kUsageError;
    }
    try {
        std::error_code ec;
        fs::path abs = fs::absolute(root, ec);
        return run(ec ? root : abs, json, args);
    } catch (const Failure& f) {
        if (json) std::cout << Json{{"error", {{"code", f.code == kUsageError ? "usage" : cv_status_name(f.code)}, {"message", f.message}}}}.dump(2) << "\n";
        std::cerr << "cv: " << f.message << "\n";
        if (f.code == kUsageError) std::cerr << "see 'cv help'\n";
        return f.code;
    } catch (const std::exception& e) {
        std::cerr << "cv: " << e.what() << "\n";
        return CV_ERR_INTERNAL;
    }
}
