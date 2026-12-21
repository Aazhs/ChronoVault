#include "chronovault/sync/transport.h"

#include "chronovault/model_json.h"

#include <algorithm>

namespace chronovault::sync {

std::vector<PushResult> MockSyncServer::push(const std::vector<Operation>& batch) {
    std::lock_guard lk(mu_);
    std::vector<PushResult> out;
    for (const auto& op : batch) {
        PushResult r;
        r.operation_id = op.id;
        if (auto it = rejections_.find(op.id); it != rejections_.end()) {
            r.status = PushStatus::rejected;
            r.error = it->second;
            out.push_back(std::move(r));
            break;  // stop at first rejection (ordering)
        }
        if (!keys_.insert(op.idempotency_key).second) {
            r.status = PushStatus::duplicate;
        } else {
            log_.push_back(op);
            r.status = PushStatus::accepted;
        }
        out.push_back(std::move(r));
    }
    return out;
}

Result<PullResult> MockSyncServer::pull(const std::string& since_cursor) const {
    std::size_t from = 0;
    if (!since_cursor.empty()) {
        try {
            std::size_t used = 0;
            from = std::stoull(since_cursor, &used);
            if (used != since_cursor.size()) throw std::invalid_argument("x");
        } catch (...) {
            return Error{ErrorCode::invalid_argument, "bad cursor: " + since_cursor};
        }
    }
    std::lock_guard lk(mu_);
    PullResult r;
    from = std::min(from, log_.size());
    r.operations.assign(log_.begin() + static_cast<std::ptrdiff_t>(from), log_.end());
    r.next_cursor = std::to_string(log_.size());
    return r;
}

void MockSyncServer::reject_operation(const std::string& id, ErrorCode code, std::string message) {
    std::lock_guard lk(mu_);
    rejections_[id] = Error{code, std::move(message)};
}

std::vector<Operation> MockSyncServer::log() const {
    std::lock_guard lk(mu_);
    return log_;
}

std::size_t MockSyncServer::log_size() const {
    std::lock_guard lk(mu_);
    return log_.size();
}

// Decrements a fault counter if positive; true when a fault should fire.
static bool consume(std::atomic<int>& counter) {
    int v = counter.load();
    while (v > 0) {
        if (counter.compare_exchange_weak(v, v - 1)) return true;
    }
    return false;
}

Result<std::vector<PushResult>> MockSyncTransport::push(const std::vector<Operation>& batch) {
    ++push_calls_;
    if (offline_) return Error{ErrorCode::transport_error, "offline"};
    if (consume(fail_pushes_)) return Error{ErrorCode::transport_error, "injected push failure"};
    auto results = server_->push(batch);
    if (consume(lose_responses_)) return Error{ErrorCode::transport_error, "response lost"};
    return results;
}

Result<PullResult> MockSyncTransport::pull(const std::string& since_cursor) {
    ++pull_calls_;
    if (offline_) return Error{ErrorCode::transport_error, "offline"};
    if (consume(fail_pulls_)) return Error{ErrorCode::transport_error, "injected pull failure"};
    auto r = server_->pull(since_cursor);
    if (r.ok() && reverse_pull_) std::reverse(r.value().operations.begin(), r.value().operations.end());
    return r;
}

} // namespace chronovault::sync
