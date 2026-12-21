#include "chronovault/sync/queue.h"

namespace chronovault::sync {

std::string_view to_string(QueueState s) noexcept {
    switch (s) {
        case QueueState::pending: return "pending";
        case QueueState::in_flight: return "in_flight";
        case QueueState::failed: return "failed";
        case QueueState::acked: return "acked";
    }
    return "pending";
}

Result<QueueState> queue_state_from_string(std::string_view s) {
    for (auto st : {QueueState::pending, QueueState::in_flight, QueueState::failed, QueueState::acked})
        if (to_string(st) == s) return st;
    return Error{ErrorCode::invalid_argument, "unknown queue state: " + std::string(s)};
}

struct OperationQueue::Node {
    QueuedOperation rec;
    Node* prev = nullptr;
    Node* next = nullptr;
};

static std::size_t idx(QueueState s) { return static_cast<std::size_t>(s); }

OperationQueue::~OperationQueue() {
    for (Node* n = head_; n;) {
        Node* next = n->next;
        delete n;
        n = next;
    }
}

bool OperationQueue::enqueue(const Operation& op) {
    QueuedOperation rec;
    rec.operation = op;
    return enqueue_record(rec);
}

bool OperationQueue::enqueue_record(const QueuedOperation& rec) {
    std::lock_guard lk(mu_);
    const auto& op = rec.operation;
    if (by_id_.count(op.id) || by_key_.count(op.idempotency_key)) return false;
    Node* n = new Node{rec, nullptr, nullptr};
    by_id_.emplace(op.id, n);
    by_key_.emplace(op.idempotency_key, n);
    ++counts_[idx(rec.state)];
    link_back_locked(n);
    return true;
}

void OperationQueue::link_back_locked(Node* n) {
    n->prev = tail_;
    n->next = nullptr;
    if (tail_) tail_->next = n; else head_ = n;
    tail_ = n;
}

void OperationQueue::unlink_locked(Node* n) {
    if (n->prev) n->prev->next = n->next; else head_ = n->next;
    if (n->next) n->next->prev = n->prev; else tail_ = n->prev;
    by_id_.erase(n->rec.operation.id);
    by_key_.erase(n->rec.operation.idempotency_key);
    --counts_[idx(n->rec.state)];
    delete n;
}

std::optional<QueuedOperation> OperationQueue::peek() const {
    std::lock_guard lk(mu_);
    if (!head_) return std::nullopt;
    return head_->rec;
}

std::optional<QueuedOperation> OperationQueue::dequeue() {
    std::lock_guard lk(mu_);
    if (!head_) return std::nullopt;
    QueuedOperation out = head_->rec;
    unlink_locked(head_);
    return out;
}

std::optional<QueuedOperation> OperationQueue::find(const std::string& id) const {
    std::lock_guard lk(mu_);
    auto it = by_id_.find(id);
    if (it == by_id_.end()) return std::nullopt;
    return it->second->rec;
}

std::optional<QueuedOperation> OperationQueue::find_by_key(const std::string& key) const {
    std::lock_guard lk(mu_);
    auto it = by_key_.find(key);
    if (it == by_key_.end()) return std::nullopt;
    return it->second->rec;
}

bool OperationQueue::contains(const std::string& id) const {
    std::lock_guard lk(mu_);
    return by_id_.count(id) != 0;
}

bool OperationQueue::contains_key(const std::string& key) const {
    std::lock_guard lk(mu_);
    return by_key_.count(key) != 0;
}

bool OperationQueue::set_state(const std::string& id, QueueState state, std::uint32_t attempts,
                               TimeMs next_attempt_at, std::string last_error) {
    std::lock_guard lk(mu_);
    auto it = by_id_.find(id);
    if (it == by_id_.end()) return false;
    auto& rec = it->second->rec;
    --counts_[idx(rec.state)];
    ++counts_[idx(state)];
    rec.state = state;
    rec.attempts = attempts;
    rec.next_attempt_at = next_attempt_at;
    rec.last_error = std::move(last_error);
    return true;
}

bool OperationQueue::mark_in_flight(const std::string& id) {
    std::lock_guard lk(mu_);
    auto it = by_id_.find(id);
    if (it == by_id_.end()) return false;
    auto& rec = it->second->rec;
    --counts_[idx(rec.state)];
    ++counts_[idx(QueueState::in_flight)];
    rec.state = QueueState::in_flight;
    return true;
}

bool OperationQueue::mark_acked(const std::string& id) {
    std::lock_guard lk(mu_);
    auto it = by_id_.find(id);
    if (it == by_id_.end()) return false;
    auto& rec = it->second->rec;
    --counts_[idx(rec.state)];
    ++counts_[idx(QueueState::acked)];
    rec.state = QueueState::acked;
    return true;
}

bool OperationQueue::remove(const std::string& id) {
    std::lock_guard lk(mu_);
    auto it = by_id_.find(id);
    if (it == by_id_.end()) return false;
    unlink_locked(it->second);
    return true;
}

std::size_t OperationQueue::purge_acked() {
    std::lock_guard lk(mu_);
    std::size_t n = 0;
    for (Node* p = head_; p;) {
        Node* next = p->next;
        if (p->rec.state == QueueState::acked) {
            unlink_locked(p);
            ++n;
        }
        p = next;
    }
    return n;
}

std::vector<QueuedOperation> OperationQueue::snapshot() const {
    std::lock_guard lk(mu_);
    std::vector<QueuedOperation> out;
    out.reserve(by_id_.size());
    for (Node* p = head_; p; p = p->next) out.push_back(p->rec);
    return out;
}

std::size_t OperationQueue::size() const {
    std::lock_guard lk(mu_);
    return by_id_.size();
}

std::size_t OperationQueue::count(QueueState s) const {
    std::lock_guard lk(mu_);
    return counts_[idx(s)];
}

} // namespace chronovault::sync
