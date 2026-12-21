#include "chronovault/sync/engine.h"

#include "chronovault/log.h"

#include <algorithm>
#include <unordered_map>

namespace chronovault::sync {

static constexpr const char* kLog = "sync.engine";

namespace {

// Sync transports reference whole operation blobs. Count each changed file
// logically, and each content hash at most once as new in a batch.
class BatchStats {
public:
    BatchStats(const SyncEngineConfig& cfg, DeltaStats* stats) : cfg_(cfg), stats_(stats) {
        if (stats_) *stats_ = {};
    }

    void add(const Operation& op, std::optional<bool> uploaded = std::nullopt) {
        if (!stats_ || !op.after_hash || op.before_hash == op.after_hash ||
            op.kind == OperationKind::move || op.kind == OperationKind::rename) return;
        const auto& hash = *op.after_hash;
        auto sizes = cfg_.blob_sizes ? cfg_.blob_sizes(hash) : std::nullopt;
        if (!sizes) {
            ++stats_->unavailable_blobs;
            return;
        }
        const auto [plain, stored] = *sizes;
        stats_->logical_bytes_changed += plain;
        if (uploaded.value_or(true) && seen_.insert(hash).second) {
            stats_->new_chunk_bytes += plain;
            if (uploaded.value_or(false)) stats_->uploaded_bytes += stored;
        } else {
            stats_->reused_chunk_bytes += plain;
        }
    }

private:
    const SyncEngineConfig& cfg_;
    DeltaStats* stats_;
    std::unordered_set<std::string> seen_;
};

} // namespace

Json to_json(const ImportResult& r) {
    Json arr = Json::array();
    for (const auto& b : r.conflict_branches) arr.push_back(to_json(b));
    return Json{{"imported", r.imported}, {"skipped", r.skipped}, {"conflict_branches", std::move(arr)},
                {"delta_stats", chronovault::to_json(r.delta_stats)}};
}

SyncEngine::SyncEngine(SyncEngineConfig config, SyncEngineDeps deps)
    : cfg_(std::move(config)),
      queue_(std::move(deps.queue)),
      transport_(std::move(deps.transport)),
      sink_(std::move(deps.sink)),
      clock_(deps.clock ? std::move(deps.clock) : std::make_shared<SystemClock>()),
      lamport_(deps.lamport ? std::move(deps.lamport) : std::make_shared<LamportClock>()),
      retry_(cfg_.retry) {
    cursor_ = queue_->cursor();
    if (cfg_.push_batch_size == 0) cfg_.push_batch_size = 1;
}

Result<bool> SyncEngine::enqueue(const Operation& op) {
    if (op.workspace_id != cfg_.workspace_id)
        return Error{ErrorCode::invalid_argument, "operation belongs to another workspace"};
    return queue_->enqueue(op);
}

std::vector<QueuedOperation> SyncEngine::pending(DeltaStats* stats) const {
    auto all = queue_->snapshot();
    all.erase(std::remove_if(all.begin(), all.end(), [](const auto& r) { return r.state == QueueState::acked; }),
              all.end());
    if (stats) {
        BatchStats batch(cfg_, stats);
        for (const auto& r : all) batch.add(r.operation);
    }
    return all;
}

Result<std::size_t> SyncEngine::ack(const std::vector<std::string>& ids, DeltaStats* stats,
                                    const std::unordered_set<std::string>* uploaded_hashes) {
    BatchStats batch(cfg_, stats);
    std::size_t n = 0;
    for (const auto& id : ids) {
        auto rec = queue_->find(id);
        if (!rec || rec->state == QueueState::acked) continue;
        CV_RETURN_IF_ERROR(queue_->ack(id));
        std::optional<bool> uploaded;
        if (uploaded_hashes && rec->operation.after_hash)
            uploaded = uploaded_hashes->contains(*rec->operation.after_hash);
        batch.add(rec->operation, uploaded);
        ++n;
    }
    return n;
}

Result<std::size_t> SyncEngine::retry_failed() {
    std::size_t n = 0;
    for (const auto& rec : queue_->snapshot()) {
        if (rec.state != QueueState::failed) continue;
        CV_RETURN_IF_ERROR(queue_->record_attempt(rec.operation.id, QueueState::pending, 0, 0, ""));
        ++n;
    }
    return n;
}

std::size_t SyncEngine::held_count() const {
    std::lock_guard lk(mu_);
    return held_.size();
}

void SyncEngine::handle_failure(const QueuedOperation& rec, const Error& err, TimeMs now, RunReport& rep) {
    const std::uint32_t attempts = rec.attempts + 1;
    auto decision = retry_.decide(attempts, err.code);
    std::string msg = std::string(to_string(err.code)) + ": " + err.message;
    Status st;
    if (decision.retry) {
        st = queue_->record_attempt(rec.operation.id, QueueState::pending, attempts, now + decision.delay_ms, msg);
        ++rep.retried;
    } else {
        st = queue_->record_attempt(rec.operation.id, QueueState::failed, attempts, 0, msg);
        ++rep.failed;
        log::warn(kLog, "operation " + rec.operation.id + " marked failed: " + msg);
    }
    if (!st.ok()) log::error(kLog, "cannot journal attempt: " + st.message());
}

Result<RunReport> SyncEngine::run_once(const LongOpContext& ctx) {
    std::lock_guard run_lk(run_mu_);
    RunReport rep;
    BatchStats pushed(cfg_, &rep.delta_stats);
    CV_RETURN_IF_ERROR(ctx.check_cancel());

    // ---- push phase ----
    const TimeMs now = clock_->now();
    std::vector<QueuedOperation> batch;
    for (auto& rec : queue_->snapshot()) {
        if (rec.state == QueueState::acked) continue;
        // Preserve causal order: a failed, in-flight or not-yet-due op blocks later ones.
        if (rec.state != QueueState::pending || rec.next_attempt_at > now) break;
        batch.push_back(std::move(rec));
        if (batch.size() >= cfg_.push_batch_size) break;
    }
    if (!batch.empty()) {
        std::vector<Operation> ops;
        for (const auto& r : batch) {
            queue_->mark_in_flight(r.operation.id);
            ops.push_back(r.operation);
        }
        rep.pushed = batch.size();
        auto res = transport_->push(ops);
        if (!res.ok()) {
            rep.push_status = res.status();
            for (const auto& r : batch) handle_failure(r, res.error(), now, rep);
        } else {
            std::unordered_map<std::string, const PushResult*> by_id;
            for (const auto& pr : *res) by_id[pr.operation_id] = &pr;
            for (const auto& r : batch) {
                auto it = by_id.find(r.operation.id);
                if (it == by_id.end()) {
                    // No verdict (batch stopped earlier): back to pending, no penalty.
                    (void)queue_->record_attempt(r.operation.id, QueueState::pending, r.attempts,
                                                 r.next_attempt_at, r.last_error);
                } else if (it->second->status == PushStatus::rejected) {
                    handle_failure(r, it->second->error.value_or(Error{ErrorCode::internal, "rejected"}), now, rep);
                } else {
                    auto st = queue_->ack(r.operation.id);
                    if (st.ok()) {
                        ++rep.acked;
                        pushed.add(r.operation, it->second->uploaded_blob);
                    } else {
                        log::error(kLog, "ack failed: " + st.message());
                    }
                }
            }
        }
        ctx.report("push", rep.acked, rep.pushed);
    }
    CV_RETURN_IF_ERROR(ctx.check_cancel());

    // ---- pull phase ----
    auto pulled = transport_->pull(cursor_);
    if (!pulled.ok()) {
        rep.pull_status = pulled.status();
        return rep;
    }
    std::vector<Operation> remote;
    for (auto& op : pulled->operations) {
        if (op.workspace_id != cfg_.workspace_id) {
            ++rep.dropped_remote;
            log::warn(kLog, "dropping pulled operation " + op.id + " from foreign workspace");
            continue;
        }
        remote.push_back(std::move(op));
    }
    const std::size_t total = remote.size();
    auto imp = import_remote(std::move(remote));
    if (!imp.ok()) {
        rep.pull_status = imp.status();
        return rep;
    }
    rep.import = std::move(*imp);
    cursor_ = pulled->next_cursor;
    {
        // Only persist the cursor when nothing is waiting for a parent, so a
        // restart re-pulls (and dedupes) held operations instead of losing them.
        std::lock_guard lk(mu_);
        if (held_.empty()) {
            auto st = queue_->set_cursor(cursor_);
            if (!st.ok()) log::warn(kLog, "cannot persist cursor: " + st.message());
        }
    }
    ctx.report("pull", rep.import.imported, total);
    return rep;
}

namespace {
struct Group {
    std::string base;
    std::vector<Operation> ops;
};
}  // namespace

Result<ImportResult> SyncEngine::import_remote(std::vector<Operation> ops) {
    for (const auto& op : ops)
        if (op.workspace_id != cfg_.workspace_id)
            return Error{ErrorCode::invalid_argument, "remote operation " + op.id + " belongs to another workspace"};

    std::lock_guard lk(mu_);
    ImportResult res;
    BatchStats imported(cfg_, &res.delta_stats);

    std::vector<Operation> work = std::move(held_);
    held_.clear();
    std::unordered_set<std::string> prev_held;
    std::unordered_set<std::string> in_work;
    for (const auto& h : work) {
        prev_held.insert(h.id);
        in_work.insert(h.id);
    }

    for (auto& op : ops) {
        lamport_->observe(op.lamport);
        if (op.device_id == cfg_.device_id) {  // echo of our own op
            if (queue_->contains(op.id)) (void)queue_->ack(op.id);
            seen_ids_.insert(op.id);
            ++res.skipped;
            continue;
        }
        if (seen_ids_.count(op.id) || seen_keys_.count(op.idempotency_key) || in_work.count(op.id) ||
            sink_->has_version(op.version_id)) {
            ++res.skipped;
            continue;
        }
        in_work.insert(op.id);
        work.push_back(std::move(op));
    }

    std::vector<Group> groups;
    std::unordered_map<std::string, std::size_t> group_of_version;
    auto mark_seen = [this, &imported](const Operation& op) {
        imported.add(op);
        seen_ids_.insert(op.id);
        seen_keys_.insert(op.idempotency_key);
    };
    // On failure: everything not yet materialized is held again, nothing is lost.
    auto bail = [&](std::vector<Operation> rest, std::size_t first_group, Error err) -> Result<ImportResult> {
        for (std::size_t g = first_group; g < groups.size(); ++g)
            for (auto& o : groups[g].ops) rest.push_back(std::move(o));
        held_ = std::move(rest);
        return err;
    };

    bool progress = true;
    while (progress && !work.empty()) {
        progress = false;
        std::vector<Operation> rest;
        for (std::size_t i = 0; i < work.size(); ++i) {
            Operation& op = work[i];
            auto head = sink_->head_version();
            if (op.parent_version_id) {
                const std::string& parent = *op.parent_version_id;
                if (auto g = group_of_version.find(parent); g != group_of_version.end()) {
                    group_of_version[op.version_id] = g->second;
                    groups[g->second].ops.push_back(std::move(op));
                    progress = true;
                    continue;
                }
                if (!sink_->has_version(parent)) {
                    rest.push_back(std::move(op));
                    continue;
                }
                if (!(head && *head == parent)) {  // diverged: never auto-merge
                    group_of_version[op.version_id] = groups.size();
                    groups.push_back({parent, {}});
                    groups.back().ops.push_back(std::move(op));
                    progress = true;
                    continue;
                }
            } else if (head) {  // parentless op on non-empty history
                group_of_version[op.version_id] = groups.size();
                groups.push_back({"", {}});
                groups.back().ops.push_back(std::move(op));
                progress = true;
                continue;
            }
            auto st = sink_->apply_remote(op);
            if (!st.ok()) {
                std::vector<Operation> held = std::move(rest);
                for (std::size_t j = i; j < work.size(); ++j) held.push_back(std::move(work[j]));
                return bail(std::move(held), 0, st.error());
            }
            mark_seen(op);
            ++res.imported;
            progress = true;
        }
        work = std::move(rest);
    }

    for (std::size_t g = 0; g < groups.size(); ++g) {
        auto br = sink_->create_conflict_branch(groups[g].base, groups[g].ops);
        if (!br.ok()) {
            std::vector<Operation> held = std::move(work);
            return bail(std::move(held), g, br.error());
        }
        for (const auto& o : groups[g].ops) mark_seen(o);
        res.imported += groups[g].ops.size();
        res.conflict_branches.push_back(std::move(*br));
    }

    for (const auto& o : work)  // still waiting for their parent
        if (!prev_held.count(o.id)) ++res.skipped;
    if (!work.empty())
        log::info(kLog, std::to_string(work.size()) + " remote operation(s) awaiting parent version");
    held_ = std::move(work);
    return res;
}

} // namespace chronovault::sync
