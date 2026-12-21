#pragma once
// In-memory FIFO queue of operations awaiting sync (CV-05).
//
// Backed by a hand-written doubly linked list (own nodes) plus hash indexes by
// operation id and idempotency key. enqueue / peek / dequeue / find / state
// updates / remove are O(1). All methods are internally synchronized and
// return copies, never references into the list.

#include "chronovault/model.h"
#include "chronovault/sync/clock.h"

#include <array>
#include <cstddef>
#include <mutex>
#include <optional>
#include <string>
#include <string_view>
#include <unordered_map>
#include <vector>

namespace chronovault::sync {

enum class QueueState { pending, in_flight, failed, acked };

std::string_view to_string(QueueState s) noexcept;
Result<QueueState> queue_state_from_string(std::string_view s);

/// contracts/operation.schema.json "QueuedOperation".
struct QueuedOperation {
    Operation operation;
    std::uint32_t attempts = 0;
    QueueState state = QueueState::pending;
    TimeMs next_attempt_at = 0;  // 0 = immediately
    std::string last_error;

    friend bool operator==(const QueuedOperation&, const QueuedOperation&) = default;
};

class OperationQueue {
public:
    OperationQueue() = default;
    ~OperationQueue();
    OperationQueue(const OperationQueue&) = delete;
    OperationQueue& operator=(const OperationQueue&) = delete;

    /// Appends a pending record. Returns false (no-op) if the operation id or
    /// idempotency_key is already present in the queue.
    bool enqueue(const Operation& op);
    /// Restores a full record (used by journal replay). Same dedupe rule.
    bool enqueue_record(const QueuedOperation& rec);

    /// Front record (oldest, any state) without removing it.
    std::optional<QueuedOperation> peek() const;
    /// Removes and returns the front record.
    std::optional<QueuedOperation> dequeue();

    std::optional<QueuedOperation> find(const std::string& id) const;
    std::optional<QueuedOperation> find_by_key(const std::string& idempotency_key) const;
    bool contains(const std::string& id) const;
    bool contains_key(const std::string& idempotency_key) const;

    /// Overwrites the mutable fields of a record. Returns false if unknown id.
    bool set_state(const std::string& id, QueueState state, std::uint32_t attempts,
                   TimeMs next_attempt_at, std::string last_error);
    bool mark_in_flight(const std::string& id);
    bool mark_acked(const std::string& id);
    /// Removes any record by id in O(1). Returns false if unknown.
    bool remove(const std::string& id);
    /// Removes all acked records; returns how many.
    std::size_t purge_acked();

    /// FIFO-ordered copy of all records.
    std::vector<QueuedOperation> snapshot() const;
    std::size_t size() const;
    std::size_t count(QueueState s) const;

private:
    struct Node;
    void link_back_locked(Node* n);
    void unlink_locked(Node* n);  // unlinks and deletes, fixes indexes/counters

    mutable std::mutex mu_;
    Node* head_ = nullptr;
    Node* tail_ = nullptr;
    std::unordered_map<std::string, Node*> by_id_;
    std::unordered_map<std::string, Node*> by_key_;
    std::array<std::size_t, 4> counts_{};
};

} // namespace chronovault::sync
