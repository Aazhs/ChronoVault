#pragma once
// Offline sync engine (CV-05). See docs/core/sync.md.

#include "chronovault/cancel.h"
#include "chronovault/model_json.h"
#include "chronovault/sync/clock.h"
#include "chronovault/sync/durable_queue.h"
#include "chronovault/sync/lamport.h"
#include "chronovault/sync/retry.h"
#include "chronovault/sync/transport.h"

#include <functional>
#include <memory>
#include <mutex>
#include <optional>
#include <string>
#include <unordered_set>
#include <vector>

namespace chronovault::sync {

/// What the sync engine needs from the version graph (implemented by the
/// history layer; faked in tests). Called with the engine's import lock held.
class IHistorySink {
public:
    virtual ~IHistorySink() = default;
    virtual bool has_version(const std::string& version_id) const = 0;
    /// Head version of the local current branch; nullopt for empty history.
    virtual std::optional<std::string> head_version() const = 0;
    /// Fast-forward: op.parent_version_id == head_version() (or empty history
    /// and no parent). Must create the version and advance the head.
    virtual Status apply_remote(const Operation& op) = 0;
    /// Materialize `divergent_ops` (a chain, oldest first, first op's parent is
    /// `base_version_id`; empty string for a parentless op on non-empty
    /// history) as a new branch with origin conflict. Must not move the
    /// current head and must not discard anything.
    virtual Result<Branch> create_conflict_branch(const std::string& base_version_id,
                                                  const std::vector<Operation>& divergent_ops) = 0;
};

/// Result of an import; matches cv_sync_import JSON.
struct ImportResult {
    std::size_t imported = 0;  // applied or placed on a conflict branch
    std::size_t skipped = 0;   // echoes, duplicates, ops held awaiting their parent
    std::vector<Branch> conflict_branches;
    DeltaStats delta_stats;
};
Json to_json(const ImportResult& r);

struct RunReport {
    std::size_t pushed = 0;   // ops sent to the transport
    std::size_t acked = 0;    // ops accepted or reported duplicate
    std::size_t retried = 0;  // rescheduled after a retryable error
    std::size_t failed = 0;   // moved to failed
    std::size_t dropped_remote = 0;  // pulled ops from a foreign workspace (ignored)
    ImportResult import;
    Status push_status;
    Status pull_status;
    DeltaStats delta_stats;  // acknowledged push batch
};

struct SyncEngineConfig {
    std::string workspace_id;
    std::string device_id;
    RetryConfig retry;
    std::size_t push_batch_size = 50;
    // Optional size lookup for local blobs: {plaintext, stored payload}.
    std::function<std::optional<std::pair<std::uint64_t, std::uint64_t>>(std::string_view)> blob_sizes{};
};

struct SyncEngineDeps {
    std::shared_ptr<DurableOperationQueue> queue;  // required
    std::shared_ptr<ISyncTransport> transport;     // required
    std::shared_ptr<IHistorySink> sink;            // required
    std::shared_ptr<IClock> clock;                 // default SystemClock
    std::shared_ptr<LamportClock> lamport;         // default fresh LamportClock
};

class SyncEngine {
public:
    SyncEngine(SyncEngineConfig config, SyncEngineDeps deps);

    /// Queue an already stamped local operation. Ok(false) if its id or
    /// idempotency_key is already queued (no-op).
    Result<bool> enqueue(const Operation& op);

    /// One sync cycle: push due ops in FIFO order, then pull and import.
    /// Transport failures are reported in the RunReport; only cancellation is
    /// returned as an error.
    Result<RunReport> run_once(const LongOpContext& ctx = {});

    /// Validate and import remote operations (see docs/core/sync.md).
    /// invalid_argument (nothing imported) if any op has another workspace_id.
    Result<ImportResult> import_remote(std::vector<Operation> ops);

    /// Queue records that are not acked yet (pending, in_flight, failed), FIFO.
    std::vector<QueuedOperation> pending(DeltaStats* stats = nullptr) const;
    /// Marks ids acknowledged by the server; unknown ids are ignored. Returns count.
    Result<std::size_t> ack(const std::vector<std::string>& ids, DeltaStats* stats = nullptr,
                            const std::unordered_set<std::string>* uploaded_hashes = nullptr);
    /// Moves failed records back to pending with attempts reset. Returns count.
    Result<std::size_t> retry_failed();

    /// Remote operations received but waiting for their parent version.
    std::size_t held_count() const;
    const std::shared_ptr<LamportClock>& lamport() const { return lamport_; }

private:
    void handle_failure(const QueuedOperation& rec, const Error& err, TimeMs now, RunReport& rep);

    SyncEngineConfig cfg_;
    std::shared_ptr<DurableOperationQueue> queue_;
    std::shared_ptr<ISyncTransport> transport_;
    std::shared_ptr<IHistorySink> sink_;
    std::shared_ptr<IClock> clock_;
    std::shared_ptr<LamportClock> lamport_;

    std::mutex run_mu_;  // serializes run_once; guards retry_
    RetryPolicy retry_;
    std::string cursor_;

    mutable std::mutex mu_;  // import state
    std::vector<Operation> held_;
    std::unordered_set<std::string> seen_ids_;
    std::unordered_set<std::string> seen_keys_;
};

} // namespace chronovault::sync
