#pragma once
// Crash-safe operation queue: OperationQueue + append-only JSON-lines journal.
//
// Journal file: <dir>/sync_queue.journal, one JSON object per line:
//   {"t":"enqueue","op":Operation}
//   {"t":"attempt","id":..,"state":"pending|failed","attempts":n,"next_attempt_at":ms,"error":".."}
//   {"t":"ack","id":..}
//   {"t":"cursor","v":".."}          (last pulled remote cursor)
// Each record is written with a trailing '\n' and fsynced before the call
// returns. On open the journal is replayed; a final line without '\n' (torn
// write) or unparsable lines are ignored with a warning, and a torn tail is
// truncated. in_flight is never journaled: after a crash such records are
// pending again (the server dedupes by idempotency key).

#include "chronovault/model_json.h"
#include "chronovault/sync/queue.h"

#include <filesystem>
#include <memory>
#include <mutex>
#include <string>

namespace chronovault::sync {

struct DurableQueueOptions {
    bool fsync = true;
    /// Auto-compact when acked records >= this and outnumber live records.
    std::size_t compact_min_acked = 64;
};

/// Journal-backed queue. Thread-safe.
class DurableOperationQueue {
public:
    static Result<std::unique_ptr<DurableOperationQueue>> open(const std::filesystem::path& state_dir,
                                                               DurableQueueOptions options = {});
    ~DurableOperationQueue();
    DurableOperationQueue(const DurableOperationQueue&) = delete;
    DurableOperationQueue& operator=(const DurableOperationQueue&) = delete;

    /// Ok(true) if enqueued, Ok(false) if the id/idempotency_key already exists (no-op).
    Result<bool> enqueue(const Operation& op);
    /// Journals a state change; state must be pending or failed.
    Status record_attempt(const std::string& id, QueueState state, std::uint32_t attempts,
                          TimeMs next_attempt_at, const std::string& last_error);
    /// In-memory only (not journaled).
    bool mark_in_flight(const std::string& id);
    /// not_found if unknown. May trigger auto-compaction.
    Status ack(const std::string& id);

    std::optional<QueuedOperation> peek() const { return queue_.peek(); }
    std::optional<QueuedOperation> find(const std::string& id) const { return queue_.find(id); }
    bool contains(const std::string& id) const { return queue_.contains(id); }
    std::vector<QueuedOperation> snapshot() const { return queue_.snapshot(); }
    std::size_t size() const { return queue_.size(); }
    std::size_t count(QueueState s) const { return queue_.count(s); }

    std::string cursor() const;
    Status set_cursor(const std::string& cursor);

    /// Rewrites the journal atomically (temp + rename) without acked records.
    Status compact();

    const std::filesystem::path& journal_path() const { return journal_path_; }

private:
    DurableOperationQueue(std::filesystem::path dir, DurableQueueOptions opt);
    Status replay();
    Status append_locked(const Json& record);
    Status compact_locked();
    Status maybe_compact_locked();

    struct Journal;  // pimpl: append file handle
    mutable std::mutex mu_;
    std::filesystem::path dir_;
    std::filesystem::path journal_path_;
    DurableQueueOptions opt_;
    OperationQueue queue_;
    std::string cursor_;
    std::unique_ptr<Journal> journal_;
};

} // namespace chronovault::sync
