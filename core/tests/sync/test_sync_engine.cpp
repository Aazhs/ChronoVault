#include "sync_test_util.h"

#include "chronovault/sync/queue_json.h"

#include <thread>

using namespace cvt;

namespace {

RetryConfig test_retry() { return {1000, 8000, 3, 1}; }

struct Device {
    std::string id = new_id();
    TempDir dir;
    std::shared_ptr<ManualClock> clock = std::make_shared<ManualClock>(1'000'000);
    std::shared_ptr<FakeHistory> hist = std::make_shared<FakeHistory>();
    std::shared_ptr<MockSyncTransport> tr;
    std::shared_ptr<DurableOperationQueue> queue;
    std::shared_ptr<LamportClock> lamport = std::make_shared<LamportClock>();
    std::unique_ptr<SyncEngine> eng;

    explicit Device(std::shared_ptr<MockSyncServer> server) : tr(std::make_shared<MockSyncTransport>(server)) {
        reopen();
    }
    /// (Re)creates queue + engine from the state dir: a crash/restart.
    void reopen() {
        eng.reset();
        queue.reset();
        auto q = DurableOperationQueue::open(dir.path);
        queue = std::shared_ptr<DurableOperationQueue>(std::move(*q));
        SyncEngineConfig cfg;
        cfg.workspace_id = ws();
        cfg.device_id = id;
        cfg.retry = test_retry();
        eng = std::make_unique<SyncEngine>(cfg, SyncEngineDeps{queue, tr, hist, clock, lamport});
    }
    /// What the ops engine does: stamp, commit locally, enqueue for sync.
    Operation commit() {
        Operation op = make_op(id, hist->head_version(), lamport->tick());
        hist->local_commit(op);
        auto r = eng->enqueue(op);
        CV_CHECK(r.ok() && *r);
        return op;
    }
    RunReport sync() {
        auto r = eng->run_once();
        CV_CHECK(r.ok());
        return r.ok() ? *r : RunReport{};
    }
};

}  // namespace

CV_TEST(push_ack_and_pull_fast_forward) {
    auto server = std::make_shared<MockSyncServer>();
    Device a(server), b(server);
    auto o1 = a.commit();
    auto o2 = a.commit();
    CV_CHECK_EQ(a.eng->pending().size(), 2u);
    auto rep = a.sync();
    CV_CHECK_EQ(rep.pushed, 2u);
    CV_CHECK_EQ(rep.acked, 2u);
    CV_CHECK(a.eng->pending().empty());
    CV_CHECK_EQ(server->log_size(), 2u);
    CV_CHECK_EQ(rep.import.skipped, 2u);  // own echoes
    CV_CHECK(a.hist->applied.empty());

    auto rb = b.sync();
    CV_CHECK_EQ(rb.import.imported, 2u);
    CV_CHECK(rb.import.conflict_branches.empty());
    CV_CHECK(b.hist->head_version() == o2.version_id);
    CV_CHECK(b.hist->has_version(o1.version_id));
    CV_CHECK(b.lamport->value() > o2.lamport);  // observed remote lamport
    // Second pull is incremental.
    CV_CHECK_EQ(b.sync().import.imported, 0u);
}

CV_TEST(offline_retry_schedule_is_deterministic) {
    auto server = std::make_shared<MockSyncServer>();
    Device a(server);
    a.commit();
    a.tr->set_offline(true);
    RetryPolicy oracle(test_retry());
    const TimeMs t0 = a.clock->now();

    auto rep = a.sync();
    CV_CHECK_EQ(rep.retried, 1u);
    CV_CHECK(rep.push_status.code() == ErrorCode::transport_error);
    auto rec = a.eng->pending().front();
    CV_CHECK(rec.state == QueueState::pending);
    CV_CHECK_EQ(rec.attempts, 1u);
    CV_CHECK_EQ(rec.next_attempt_at, t0 + oracle.next_delay(1));
    CV_CHECK(rec.last_error.find("transport_error") == 0);

    // Not due yet unless the jitter was 0.
    int calls = a.tr->push_calls();
    if (rec.next_attempt_at > t0) {
        a.sync();
        CV_CHECK_EQ(a.tr->push_calls(), calls);
    }
    a.clock->set(rec.next_attempt_at);
    a.sync();
    CV_CHECK_EQ(a.tr->push_calls(), calls + 1);
    CV_CHECK_EQ(std::uint32_t(a.eng->pending().front().attempts), 2u);

    a.tr->set_offline(false);
    a.clock->advance(100000);
    auto ok = a.sync();
    CV_CHECK_EQ(ok.acked, 1u);
    CV_CHECK(a.eng->pending().empty());
}

CV_TEST(max_attempts_marks_failed_but_keeps_op) {
    auto server = std::make_shared<MockSyncServer>();
    Device a(server);
    auto op = a.commit();
    a.tr->set_offline(true);
    for (int i = 0; i < 3; ++i) {
        a.clock->advance(100000);
        a.sync();
    }
    auto pend = a.eng->pending();
    CV_REQUIRE(pend.size() == 1);
    CV_CHECK(pend[0].state == QueueState::failed);
    CV_CHECK_EQ(pend[0].attempts, 3u);
    CV_CHECK_EQ(pend[0].operation.id, op.id);
    int calls = a.tr->push_calls();
    a.clock->advance(100000);
    a.sync();
    CV_CHECK_EQ(a.tr->push_calls(), calls);  // failed ops are not retried automatically

    // Survives restart, and a manual retry delivers it.
    a.reopen();
    CV_CHECK(a.eng->pending()[0].state == QueueState::failed);
    a.tr->set_offline(false);
    auto n = a.eng->retry_failed();
    CV_REQUIRE(n.ok());
    CV_CHECK_EQ(*n, 1u);
    CV_CHECK_EQ(a.sync().acked, 1u);
    CV_CHECK_EQ(server->log_size(), 1u);
}

CV_TEST(non_retryable_rejection_fails_immediately_and_blocks_later_ops) {
    auto server = std::make_shared<MockSyncServer>();
    Device a(server);
    auto o1 = a.commit();
    auto o2 = a.commit();
    server->reject_operation(o1.id, ErrorCode::integrity_failure, "bad hash");
    auto rep = a.sync();
    CV_CHECK_EQ(rep.failed, 1u);
    CV_CHECK_EQ(rep.retried, 0u);
    auto pend = a.eng->pending();
    CV_REQUIRE(pend.size() == 2);
    CV_CHECK(pend[0].state == QueueState::failed);
    CV_CHECK_EQ(pend[0].attempts, 1u);
    CV_CHECK(pend[0].last_error.find("integrity_failure") == 0);
    CV_CHECK(pend[1].state == QueueState::pending);  // o2 untouched, not pushed out of order
    CV_CHECK_EQ(pend[1].attempts, 0u);
    CV_CHECK_EQ(server->log_size(), 0u);
    (void)o2;
}

CV_TEST(lost_ack_then_duplicate_is_treated_as_acked) {
    auto server = std::make_shared<MockSyncServer>();
    Device a(server);
    a.commit();
    a.tr->lose_next_push_responses(1);
    a.tr->fail_next_pulls(1);  // otherwise the pulled echo would ack it
    auto r1 = a.sync();
    CV_CHECK_EQ(r1.retried, 1u);
    CV_CHECK_EQ(server->log_size(), 1u);  // server did get it
    a.clock->advance(100000);
    auto r2 = a.sync();
    CV_CHECK_EQ(r2.acked, 1u);            // duplicate => acked
    CV_CHECK_EQ(server->log_size(), 1u);
    CV_CHECK(a.eng->pending().empty());
}

CV_TEST(queue_survives_restart_and_cursor_persists) {
    auto server = std::make_shared<MockSyncServer>();
    Device a(server), b(server);
    b.commit();
    b.sync();
    a.commit();
    a.commit();
    a.reopen();  // crash before any sync
    CV_CHECK_EQ(a.eng->pending().size(), 2u);
    auto rep = a.sync();
    CV_CHECK_EQ(rep.acked, 2u);
    CV_CHECK_EQ(rep.import.imported, 1u);  // b's op
    a.reopen();
    auto again = a.sync();
    CV_CHECK_EQ(again.import.imported, 0u);
    CV_CHECK_EQ(a.tr->pull_calls(), 2);
}

CV_TEST(offline_divergence_becomes_conflict_branch_nothing_lost) {
    auto server = std::make_shared<MockSyncServer>();
    Device a(server), b(server);
    auto root = a.commit();
    a.sync();
    b.sync();
    CV_CHECK(b.hist->head_version() == root.version_id);

    a.tr->set_offline(true);
    b.tr->set_offline(true);
    auto a1 = a.commit();
    auto b1 = b.commit();
    CV_CHECK(a1.parent_version_id == b1.parent_version_id);
    a.tr->set_offline(false);
    b.tr->set_offline(false);

    a.sync();                // pushes a1
    auto rb = b.sync();      // pushes b1, pulls a1
    CV_CHECK_EQ(rb.import.conflict_branches.size(), 1u);
    CV_CHECK(rb.import.conflict_branches[0].origin == BranchOrigin::conflict);
    CV_CHECK(rb.import.conflict_branches[0].base_version_id == root.version_id);
    CV_CHECK(rb.import.conflict_branches[0].head_version_id == a1.version_id);
    CV_CHECK(b.hist->head_version() == b1.version_id);   // local head untouched
    CV_CHECK(b.hist->has_version(a1.version_id));        // remote work preserved
    CV_CHECK(b.hist->applied.size() == 1);               // only root was fast-forwarded

    auto ra = a.sync();      // pulls b1
    CV_CHECK_EQ(ra.import.conflict_branches.size(), 1u);
    CV_CHECK(a.hist->head_version() == a1.version_id);
    CV_CHECK(a.hist->has_version(b1.version_id));
    CV_CHECK_EQ(server->log_size(), 3u);
    CV_CHECK(a.eng->pending().empty() && b.eng->pending().empty());
}

CV_TEST(conflict_chain_is_grouped_into_one_branch) {
    auto server = std::make_shared<MockSyncServer>();
    Device a(server), b(server);
    auto root = a.commit();
    a.sync();
    b.sync();
    auto a1 = a.commit();
    auto a2 = a.commit();
    auto a3 = a.commit();
    a.sync();
    b.commit();  // local divergence on b
    auto rb = b.sync();
    CV_REQUIRE(rb.import.conflict_branches.size() == 1);
    CV_CHECK_EQ(rb.import.imported, 3u);
    CV_REQUIRE(b.hist->branches.size() == 1);
    CV_CHECK_EQ(b.hist->branches[0].second.size(), 3u);
    CV_CHECK(b.hist->branches[0].second[0].id == a1.id);
    CV_CHECK(b.hist->branches[0].second[2].id == a3.id);
    CV_CHECK(rb.import.conflict_branches[0].base_version_id == root.version_id);
    (void)a2;
}

CV_TEST(out_of_order_delivery_resolved_via_holding_set) {
    auto server = std::make_shared<MockSyncServer>();
    Device a(server), b(server);
    auto o1 = a.commit();
    auto o2 = a.commit();
    auto o3 = a.commit();
    a.sync();
    b.tr->set_reverse_pull_order(true);
    auto rb = b.sync();
    CV_CHECK_EQ(rb.import.imported, 3u);
    CV_CHECK_EQ(b.eng->held_count(), 0u);
    CV_CHECK(b.hist->applied == (std::vector<std::string>{o1.id, o2.id, o3.id}));
    CV_CHECK(b.hist->head_version() == o3.version_id);
    CV_CHECK(rb.import.conflict_branches.empty());
}

CV_TEST(child_before_parent_across_batches) {
    auto server = std::make_shared<MockSyncServer>();
    Device a(server), b(server);
    auto o1 = a.commit();
    auto o2 = a.commit();
    auto r1 = b.eng->import_remote({o2});
    CV_REQUIRE(r1.ok());
    CV_CHECK_EQ(r1->imported, 0u);
    CV_CHECK_EQ(r1->skipped, 1u);
    CV_CHECK_EQ(b.eng->held_count(), 1u);
    auto again = b.eng->import_remote({o2});  // redelivery while held
    CV_CHECK_EQ(again->skipped, 1u);
    CV_CHECK_EQ(b.eng->held_count(), 1u);
    auto r2 = b.eng->import_remote({o1});
    CV_REQUIRE(r2.ok());
    CV_CHECK_EQ(r2->imported, 2u);
    CV_CHECK_EQ(b.eng->held_count(), 0u);
    CV_CHECK(b.hist->head_version() == o2.version_id);
}

CV_TEST(held_ops_do_not_advance_persisted_cursor) {
    auto server = std::make_shared<MockSyncServer>();
    Device a(server), b(server);
    a.commit();
    auto o2 = a.commit();
    // Only the child is on the server for now.
    MockSyncTransport direct(server);
    (void)direct.push({o2});
    auto rb = b.sync();
    CV_CHECK_EQ(rb.import.skipped, 1u);
    CV_CHECK_EQ(b.eng->held_count(), 1u);
    CV_CHECK(b.queue->cursor().empty());
    b.reopen();  // held set is lost, but cursor was not persisted, so it is re-pulled
    CV_CHECK_EQ(b.eng->held_count(), 0u);
    a.sync();    // parent now arrives
    auto r = b.sync();
    CV_CHECK_EQ(r.import.imported, 2u);
}

CV_TEST(own_echo_and_duplicates_skipped) {
    auto server = std::make_shared<MockSyncServer>();
    Device a(server), b(server);
    auto op = a.commit();
    auto r = a.eng->import_remote({op});
    CV_REQUIRE(r.ok());
    CV_CHECK_EQ(r->skipped, 1u);
    CV_CHECK_EQ(r->imported, 0u);
    CV_CHECK(a.eng->pending().empty());  // echo of a queued op acks it

    Operation foreign = make_op(b.id, op.version_id, 50);
    auto first = a.eng->import_remote({foreign});
    CV_REQUIRE(first.ok());
    CV_CHECK_EQ(first->imported, 1u);
    CV_CHECK(a.lamport->value() > 50);
    auto second = a.eng->import_remote({foreign});
    CV_CHECK_EQ(second->skipped, 1u);
    CV_CHECK_EQ(second->imported, 0u);
    Operation same_key = make_op(b.id, foreign.version_id, 51);
    same_key.idempotency_key = foreign.idempotency_key;
    CV_CHECK_EQ(a.eng->import_remote({same_key})->skipped, 1u);
    CV_CHECK_EQ(a.hist->applied.size(), 1u);
}

CV_TEST(wrong_workspace_rejected) {
    auto server = std::make_shared<MockSyncServer>();
    Device a(server), b(server);
    Operation good = make_op(b.id, std::nullopt);
    Operation bad = make_op(b.id, std::nullopt, 1, new_id());
    auto r = a.eng->import_remote({good, bad});
    CV_CHECK(!r.ok());
    CV_CHECK_EQ(r.code(), ErrorCode::invalid_argument);
    CV_CHECK(a.hist->applied.empty());  // all-or-nothing
    CV_CHECK_EQ(a.eng->enqueue(bad).code(), ErrorCode::invalid_argument);

    // A misbehaving server cannot poison run_once.
    MockSyncTransport direct(server);
    (void)direct.push({bad, good});
    auto rep = a.sync();
    CV_CHECK_EQ(rep.dropped_remote, 1u);
    CV_CHECK_EQ(rep.import.imported, 1u);
}

CV_TEST(enqueue_is_idempotent_and_threadsafe) {
    auto server = std::make_shared<MockSyncServer>();
    Device a(server);
    Operation op = make_op(a.id, std::nullopt);
    CV_CHECK(*a.eng->enqueue(op));
    CV_CHECK(!*a.eng->enqueue(op));
    std::vector<std::thread> ts;
    for (int t = 0; t < 4; ++t)
        ts.emplace_back([&] {
            for (int i = 0; i < 25; ++i) (void)a.eng->enqueue(make_op(a.id, std::nullopt));
        });
    for (auto& t : ts) t.join();
    CV_CHECK_EQ(a.eng->pending().size(), 101u);
}

CV_TEST(cancel_and_progress) {
    auto server = std::make_shared<MockSyncServer>();
    Device a(server);
    a.commit();
    CancelToken tok;
    tok.cancel();
    LongOpContext ctx;
    ctx.cancel = &tok;
    auto r = a.eng->run_once(ctx);
    CV_CHECK_EQ(r.code(), ErrorCode::cancelled);
    CV_CHECK_EQ(server->log_size(), 0u);

    std::vector<std::string> phases;
    LongOpContext ctx2;
    ctx2.progress = [&](std::string_view p, std::uint64_t, std::uint64_t) { phases.emplace_back(p); };
    CV_CHECK(a.eng->run_once(ctx2).ok());
    CV_CHECK(phases == (std::vector<std::string>{"push", "pull"}));
}

CV_TEST(manual_ack_and_json_shapes) {
    auto server = std::make_shared<MockSyncServer>();
    Device a(server), b(server);
    auto o1 = a.commit();
    auto o2 = a.commit();
    Json p = pending_json(a.eng->pending());
    CV_CHECK_EQ(p["pending"].size(), 2u);
    auto n = a.eng->ack({o1.id, "unknown"});
    CV_CHECK_EQ(*n, 1u);
    CV_CHECK_EQ(a.eng->pending().size(), 1u);
    CV_CHECK(a.eng->pending()[0].operation.id == o2.id);

    Device c(server);
    auto r = c.eng->import_remote({make_op(b.id, std::nullopt)});
    Json j = to_json(*r);
    CV_CHECK_EQ(j["imported"].get<int>(), 1);
    CV_CHECK_EQ(j["skipped"].get<int>(), 0);
    CV_CHECK(j["conflict_branches"].is_array());
}

CV_TEST_MAIN()
