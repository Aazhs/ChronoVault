#include "chronovault/sync/durable_queue.h"

#include "chronovault/log.h"
#include "chronovault/sync/queue_json.h"
#include "file_io.h"

#include <fstream>
#include <sstream>

namespace chronovault::sync {

namespace fs = std::filesystem;
static constexpr const char* kLog = "sync.journal";

struct DurableOperationQueue::Journal {
    detail::AppendFile file;
};

DurableOperationQueue::DurableOperationQueue(fs::path dir, DurableQueueOptions opt)
    : dir_(std::move(dir)), journal_path_(dir_ / "sync_queue.journal"), opt_(opt),
      journal_(std::make_unique<Journal>()) {}

DurableOperationQueue::~DurableOperationQueue() = default;

Result<std::unique_ptr<DurableOperationQueue>> DurableOperationQueue::open(const fs::path& state_dir,
                                                                           DurableQueueOptions options) {
    std::error_code ec;
    fs::create_directories(state_dir, ec);
    if (ec) return Error{ErrorCode::io_error, "cannot create state dir " + state_dir.string()};
    std::unique_ptr<DurableOperationQueue> q(new DurableOperationQueue(state_dir, options));
    CV_RETURN_IF_ERROR(q->replay());
    CV_RETURN_IF_ERROR(q->journal_->file.open(q->journal_path_));
    return q;
}

Status DurableOperationQueue::replay() {
    std::error_code ec;
    if (!fs::exists(journal_path_, ec)) return {};
    std::ifstream in(journal_path_, std::ios::binary);
    if (!in) return Status(ErrorCode::io_error, "cannot read " + journal_path_.string());
    std::stringstream ss;
    ss << in.rdbuf();
    const std::string data = ss.str();

    std::size_t pos = 0, good_len = 0, line_no = 0;
    while (pos < data.size()) {
        std::size_t nl = data.find('\n', pos);
        if (nl == std::string::npos) break;  // torn tail
        ++line_no;
        std::string line = data.substr(pos, nl - pos);
        pos = nl + 1;
        good_len = pos;
        if (line.empty()) continue;
        auto parsed = parse_json(line);
        if (!parsed.ok() || !parsed->is_object() || !parsed->contains("t") || !(*parsed)["t"].is_string()) {
            log::warn(kLog, "ignoring corrupt journal line " + std::to_string(line_no));
            continue;
        }
        const Json& r = *parsed;
        const std::string t = r["t"].get<std::string>();
        if (t == "enqueue") {
            auto op = r.contains("op") ? operation_from_json(r["op"]) : Result<Operation>(Error{ErrorCode::serialization_error, "no op"});
            if (!op.ok()) {
                log::warn(kLog, "ignoring invalid enqueue record at line " + std::to_string(line_no));
                continue;
            }
            queue_.enqueue(*op);
        } else if (t == "attempt") {
            auto st = r.contains("state") && r["state"].is_string()
                          ? queue_state_from_string(r["state"].get<std::string>())
                          : Result<QueueState>(Error{ErrorCode::serialization_error, "no state"});
            if (!st.ok() || !r.contains("id") || !r["id"].is_string() || !r.value("attempts", Json()).is_number_unsigned()) {
                log::warn(kLog, "ignoring invalid attempt record at line " + std::to_string(line_no));
                continue;
            }
            queue_.set_state(r["id"].get<std::string>(), *st, r["attempts"].get<std::uint32_t>(),
                             r.value("next_attempt_at", static_cast<TimeMs>(0)), r.value("error", std::string()));
        } else if (t == "ack") {
            if (r.contains("id") && r["id"].is_string()) queue_.mark_acked(r["id"].get<std::string>());
        } else if (t == "cursor") {
            if (r.contains("v") && r["v"].is_string()) cursor_ = r["v"].get<std::string>();
        } else {
            log::warn(kLog, "ignoring unknown journal record type '" + t + "'");
        }
    }
    if (good_len < data.size()) {
        log::warn(kLog, "ignoring torn last journal line (" + std::to_string(data.size() - good_len) + " bytes)");
        fs::resize_file(journal_path_, good_len, ec);
        if (ec) return Status(ErrorCode::io_error, "cannot truncate torn journal tail");
    }
    return {};
}

Status DurableOperationQueue::append_locked(const Json& record) {
    std::string line = record.dump();
    line.push_back('\n');
    return journal_->file.append(line, opt_.fsync);
}

Result<bool> DurableOperationQueue::enqueue(const Operation& op) {
    std::lock_guard lk(mu_);
    if (queue_.contains(op.id) || queue_.contains_key(op.idempotency_key)) return false;
    CV_RETURN_IF_ERROR(append_locked(Json{{"t", "enqueue"}, {"op", to_json(op)}}));
    queue_.enqueue(op);
    return true;
}

Status DurableOperationQueue::record_attempt(const std::string& id, QueueState state, std::uint32_t attempts,
                                             TimeMs next_attempt_at, const std::string& last_error) {
    if (state != QueueState::pending && state != QueueState::failed)
        return Status(ErrorCode::invalid_argument, "record_attempt state must be pending or failed");
    std::lock_guard lk(mu_);
    if (!queue_.contains(id)) return Status(ErrorCode::not_found, "unknown operation " + id);
    CV_RETURN_IF_ERROR(append_locked(Json{{"t", "attempt"},
                                          {"id", id},
                                          {"state", to_string(state)},
                                          {"attempts", attempts},
                                          {"next_attempt_at", next_attempt_at},
                                          {"error", last_error}}));
    queue_.set_state(id, state, attempts, next_attempt_at, last_error);
    return {};
}

bool DurableOperationQueue::mark_in_flight(const std::string& id) {
    std::lock_guard lk(mu_);
    return queue_.mark_in_flight(id);
}

Status DurableOperationQueue::ack(const std::string& id) {
    std::lock_guard lk(mu_);
    auto rec = queue_.find(id);
    if (!rec) return Status(ErrorCode::not_found, "unknown operation " + id);
    if (rec->state == QueueState::acked) return {};
    CV_RETURN_IF_ERROR(append_locked(Json{{"t", "ack"}, {"id", id}}));
    queue_.mark_acked(id);
    return maybe_compact_locked();
}

std::string DurableOperationQueue::cursor() const {
    std::lock_guard lk(mu_);
    return cursor_;
}

Status DurableOperationQueue::set_cursor(const std::string& cursor) {
    std::lock_guard lk(mu_);
    if (cursor == cursor_) return {};
    CV_RETURN_IF_ERROR(append_locked(Json{{"t", "cursor"}, {"v", cursor}}));
    cursor_ = cursor;
    return {};
}

Status DurableOperationQueue::compact() {
    std::lock_guard lk(mu_);
    return compact_locked();
}

Status DurableOperationQueue::maybe_compact_locked() {
    std::size_t acked = queue_.count(QueueState::acked);
    if (acked >= opt_.compact_min_acked && acked > queue_.size() - acked) return compact_locked();
    return {};
}

Status DurableOperationQueue::compact_locked() {
    std::string out;
    auto put = [&out](const Json& j) {
        out += j.dump();
        out.push_back('\n');
    };
    if (!cursor_.empty()) put(Json{{"t", "cursor"}, {"v", cursor_}});
    for (const auto& rec : queue_.snapshot()) {
        if (rec.state == QueueState::acked) continue;
        put(Json{{"t", "enqueue"}, {"op", to_json(rec.operation)}});
        QueueState st = rec.state == QueueState::in_flight ? QueueState::pending : rec.state;
        if (rec.attempts > 0 || st != QueueState::pending || rec.next_attempt_at != 0)
            put(Json{{"t", "attempt"},
                     {"id", rec.operation.id},
                     {"state", to_string(st)},
                     {"attempts", rec.attempts},
                     {"next_attempt_at", rec.next_attempt_at},
                     {"error", rec.last_error}});
    }
    journal_->file.close();
    auto st = detail::write_file_atomic(journal_path_, out, opt_.fsync);
    auto reopen = journal_->file.open(journal_path_);
    CV_RETURN_IF_ERROR(st);
    CV_RETURN_IF_ERROR(reopen);
    queue_.purge_acked();
    return {};
}

} // namespace chronovault::sync
