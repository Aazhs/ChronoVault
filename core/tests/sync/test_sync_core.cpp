#include "sync_test_util.h"

#include "chronovault/sync/queue_json.h"

#include <fstream>
#include <thread>

using namespace cvt;
namespace fs = std::filesystem;

// ---- Lamport ---------------------------------------------------------------
CV_TEST(lamport_tick_and_observe) {
    LamportClock c;
    CV_CHECK_EQ(c.tick(), 1u);
    CV_CHECK_EQ(c.tick(), 2u);
    CV_CHECK_EQ(c.observe(10), 11u);   // max(2,10)+1
    CV_CHECK_EQ(c.observe(3), 12u);    // max(11,3)+1
    CV_CHECK_EQ(c.value(), 12u);
}

CV_TEST(lamport_persisted) {
    TempDir d;
    auto f = d.path / "lamport";
    {
        auto c = LamportClock::open(f);
        CV_REQUIRE(c.ok());
        (*c)->tick();
        (*c)->observe(41);
    }
    auto c = LamportClock::open(f);
    CV_REQUIRE(c.ok());
    CV_CHECK_EQ((*c)->value(), 42u);
}

CV_TEST(lamport_thread_safe_strictly_increasing) {
    LamportClock c;
    std::vector<std::thread> ts;
    for (int i = 0; i < 4; ++i)
        ts.emplace_back([&] {
            for (int k = 0; k < 1000; ++k) c.tick();
        });
    for (auto& t : ts) t.join();
    CV_CHECK_EQ(c.value(), 4000u);
}

// ---- Queue -----------------------------------------------------------------
CV_TEST(queue_fifo_and_dedupe) {
    OperationQueue q;
    auto a = make_op(dev(), std::nullopt), b = make_op(dev(), a.version_id), c = make_op(dev(), b.version_id);
    CV_CHECK(q.enqueue(a));
    CV_CHECK(q.enqueue(b));
    CV_CHECK(q.enqueue(c));
    CV_CHECK(!q.enqueue(a));  // same id
    Operation dupkey = make_op(dev(), std::nullopt);
    dupkey.idempotency_key = b.idempotency_key;
    CV_CHECK(!q.enqueue(dupkey));  // same idempotency key
    CV_CHECK_EQ(q.size(), 3u);
    CV_CHECK(q.peek()->operation.id == a.id);
    CV_CHECK(q.dequeue()->operation.id == a.id);
    CV_CHECK(q.dequeue()->operation.id == b.id);
    CV_CHECK(!q.contains(a.id));
    CV_CHECK(!q.contains_key(a.idempotency_key));
    CV_CHECK(q.contains_key(c.idempotency_key));
    CV_CHECK(q.dequeue()->operation.id == c.id);
    CV_CHECK(!q.dequeue().has_value());
    CV_CHECK(!q.peek().has_value());
}

CV_TEST(queue_state_updates_remove_and_purge) {
    OperationQueue q;
    auto a = make_op(dev(), std::nullopt), b = make_op(dev(), a.version_id), c = make_op(dev(), b.version_id);
    q.enqueue(a); q.enqueue(b); q.enqueue(c);
    CV_CHECK_EQ(q.count(QueueState::pending), 3u);
    CV_CHECK(q.mark_in_flight(a.id));
    CV_CHECK(q.mark_acked(b.id));
    CV_CHECK(q.set_state(c.id, QueueState::failed, 3, 0, "boom"));
    CV_CHECK_EQ(q.count(QueueState::pending), 0u);
    CV_CHECK_EQ(q.count(QueueState::in_flight), 1u);
    CV_CHECK(q.find(c.id)->last_error == "boom");
    CV_CHECK(!q.mark_acked("nope"));
    CV_CHECK_EQ(q.purge_acked(), 1u);
    CV_CHECK(!q.contains(b.id));
    auto snap = q.snapshot();
    CV_REQUIRE(snap.size() == 2);
    CV_CHECK_EQ(snap[0].operation.id, a.id);
    CV_CHECK_EQ(snap[1].operation.id, c.id);
    CV_CHECK(q.remove(a.id));  // middle/front removal keeps list consistent
    CV_CHECK(q.peek()->operation.id == c.id);
}

CV_TEST(queue_many_ops_scale_linearly) {
    OperationQueue q;
    constexpr int N = 50000;
    std::string first;
    for (int i = 0; i < N; ++i) {
        auto op = make_op(dev(), std::nullopt);
        if (i == 0) first = op.id;
        q.enqueue(op);
    }
    CV_CHECK_EQ(q.size(), static_cast<std::size_t>(N));
    CV_CHECK(q.find(first).has_value());
    for (int i = 0; i < N; ++i) (void)q.dequeue();
    CV_CHECK_EQ(q.size(), 0u);
}

CV_TEST(queue_json_shapes) {
    QueuedOperation q;
    q.operation = make_op(dev(), std::nullopt);
    q.attempts = 2;
    q.state = QueueState::failed;
    q.next_attempt_at = 1767323045678;
    q.last_error = "transport_error: x";
    Json j = to_json(q);
    CV_CHECK_EQ(j["state"].get<std::string>(), "failed");
    CV_CHECK_EQ(j["next_attempt_at"].get<std::string>(), format_time_rfc3339(1767323045678));
    auto back = queued_operation_from_json(j);
    CV_REQUIRE(back.ok());
    CV_CHECK(*back == q);
    QueuedOperation fresh;
    fresh.operation = make_op(dev(), std::nullopt);
    CV_CHECK(!to_json(fresh).contains("next_attempt_at"));
    Json p = pending_json({q, fresh});
    CV_CHECK(p["pending"].is_array());
    CV_CHECK_EQ(p["pending"].size(), 2u);
    CV_CHECK(!queued_operation_from_json(Json{{"state", "bogus"}}).ok());
}

CV_TEST(time_format_roundtrip) {
    CV_CHECK_EQ(format_time_rfc3339(0), "1970-01-01T00:00:00.000Z");
    for (TimeMs t : {TimeMs{1}, TimeMs{951782400123}, TimeMs{1767323045678}, TimeMs{4102444800999}}) {
        auto p = parse_time_rfc3339(format_time_rfc3339(t));
        CV_REQUIRE(p.ok());
        CV_CHECK_EQ(*p, t);
    }
    CV_CHECK(!parse_time_rfc3339("garbage").ok());
}

// ---- Durable journal -------------------------------------------------------
CV_TEST(durable_replay_after_crash) {
    TempDir d;
    auto a = make_op(dev(), std::nullopt), b = make_op(dev(), a.version_id), c = make_op(dev(), b.version_id);
    {
        auto q = DurableOperationQueue::open(d.path);
        CV_REQUIRE(q.ok());
        CV_CHECK(*(*q)->enqueue(a));
        CV_CHECK(*(*q)->enqueue(b));
        CV_CHECK(*(*q)->enqueue(c));
        CV_CHECK(!*(*q)->enqueue(a));  // dedupe, not journaled
        CV_CHECK((*q)->ack(a.id).ok());
        CV_CHECK((*q)->mark_in_flight(b.id));  // in-flight at "crash"
        CV_CHECK((*q)->record_attempt(c.id, QueueState::failed, 5, 0, "bad").ok());
        CV_CHECK((*q)->set_cursor("17").ok());
    }  // "crash": drop without any shutdown work
    auto q = DurableOperationQueue::open(d.path);
    CV_REQUIRE(q.ok());
    auto snap = (*q)->snapshot();
    CV_REQUIRE(snap.size() == 3);
    CV_CHECK(snap[0].state == QueueState::acked);
    CV_CHECK(snap[1].state == QueueState::pending);  // in_flight recovered as pending
    CV_CHECK(snap[2].state == QueueState::failed);
    CV_CHECK_EQ(snap[2].attempts, 5u);
    CV_CHECK(snap[2].last_error == "bad");
    CV_CHECK_EQ((*q)->cursor(), "17");
    CV_CHECK(!*(*q)->enqueue(a));  // idempotency survives restart
}

CV_TEST(durable_tolerates_torn_last_line) {
    TempDir d;
    auto a = make_op(dev(), std::nullopt), b = make_op(dev(), a.version_id);
    fs::path journal;
    {
        auto q = DurableOperationQueue::open(d.path);
        CV_REQUIRE(q.ok());
        CV_REQUIRE((*q)->enqueue(a).ok());
        journal = (*q)->journal_path();
    }
    {  // simulate a write cut mid-record
        std::ofstream out(journal, std::ios::app | std::ios::binary);
        out << "{\"t\":\"enqueue\",\"op\":{\"id\":\"abc";
    }
    int warns = 0;
    log::set_sink([&](log::Level l, std::string_view, std::string_view) { if (l == log::Level::warn) ++warns; });
    log::set_min_level(log::Level::warn);
    auto q = DurableOperationQueue::open(d.path);
    CV_REQUIRE(q.ok());
    CV_CHECK(warns >= 1);
    log::set_sink(nullptr);
    CV_CHECK_EQ((*q)->size(), 1u);
    CV_CHECK(*(*q)->enqueue(b));  // appended cleanly after truncation
    q->reset();
    auto q2 = DurableOperationQueue::open(d.path);
    CV_REQUIRE(q2.ok());
    CV_CHECK_EQ((*q2)->size(), 2u);
}

CV_TEST(durable_ignores_corrupt_middle_line) {
    TempDir d;
    auto a = make_op(dev(), std::nullopt), b = make_op(dev(), a.version_id);
    fs::path journal;
    {
        auto q = DurableOperationQueue::open(d.path);
        CV_REQUIRE((*q)->enqueue(a).ok());
        journal = (*q)->journal_path();
    }
    {
        std::ofstream out(journal, std::ios::app | std::ios::binary);
        out << "not json at all\n";
    }
    auto q = DurableOperationQueue::open(d.path);
    CV_REQUIRE(q.ok());
    CV_CHECK(*(*q)->enqueue(b));
    CV_CHECK_EQ((*q)->size(), 2u);
}

CV_TEST(durable_compaction) {
    TempDir d;
    DurableQueueOptions opt;
    opt.compact_min_acked = 1000;  // manual only
    auto q = DurableOperationQueue::open(d.path, opt);
    CV_REQUIRE(q.ok());
    std::vector<Operation> ops;
    for (int i = 0; i < 20; ++i) ops.push_back(make_op(dev(), std::nullopt));
    for (auto& o : ops) CV_REQUIRE((*q)->enqueue(o).ok());
    for (int i = 0; i < 18; ++i) CV_REQUIRE((*q)->ack(ops[i].id).ok());
    CV_REQUIRE((*q)->record_attempt(ops[19].id, QueueState::pending, 2, 5000, "e").ok());
    CV_REQUIRE((*q)->set_cursor("9").ok());
    auto before = fs::file_size((*q)->journal_path());
    CV_REQUIRE((*q)->compact().ok());
    CV_CHECK(fs::file_size((*q)->journal_path()) < before / 4);
    CV_CHECK(!fs::exists(fs::path((*q)->journal_path()).concat(".tmp")));
    CV_CHECK_EQ((*q)->size(), 2u);
    CV_CHECK(*(*q)->enqueue(make_op(dev(), std::nullopt)));  // journal still appendable
    q->reset();
    auto r = DurableOperationQueue::open(d.path, opt);
    CV_REQUIRE(r.ok());
    CV_CHECK_EQ((*r)->size(), 3u);
    CV_CHECK_EQ((*r)->cursor(), "9");
    auto rec = (*r)->find(ops[19].id);
    CV_REQUIRE(rec.has_value());
    CV_CHECK_EQ(rec->attempts, 2u);
    CV_CHECK_EQ(rec->next_attempt_at, TimeMs{5000});
}

CV_TEST(durable_auto_compaction_when_acked_dominate) {
    TempDir d;
    DurableQueueOptions opt;
    opt.compact_min_acked = 4;
    auto q = DurableOperationQueue::open(d.path, opt);
    CV_REQUIRE(q.ok());
    std::vector<Operation> ops;
    for (int i = 0; i < 6; ++i) ops.push_back(make_op(dev(), std::nullopt));
    for (auto& o : ops) CV_REQUIRE((*q)->enqueue(o).ok());
    for (int i = 0; i < 5; ++i) CV_REQUIRE((*q)->ack(ops[i].id).ok());
    // Compaction ran at the 4th ack (4 acked > 2 live) and purged them; the 5th ack came after.
    CV_CHECK_EQ((*q)->size(), 2u);
    CV_CHECK_EQ((*q)->count(QueueState::acked), 1u);
}

// ---- Retry -----------------------------------------------------------------
CV_TEST(retry_backoff_ceiling_schedule) {
    RetryPolicy p({1000, 10000, 5, 7});
    CV_CHECK_EQ(p.backoff_ceiling(1), TimeMs{1000});
    CV_CHECK_EQ(p.backoff_ceiling(2), TimeMs{2000});
    CV_CHECK_EQ(p.backoff_ceiling(3), TimeMs{4000});
    CV_CHECK_EQ(p.backoff_ceiling(4), TimeMs{8000});
    CV_CHECK_EQ(p.backoff_ceiling(5), TimeMs{10000});
    CV_CHECK_EQ(p.backoff_ceiling(60), TimeMs{10000});
}

CV_TEST(retry_full_jitter_deterministic) {
    RetryPolicy a({1000, 60000, 8, 99}), b({1000, 60000, 8, 99});
    bool varied = false;
    TimeMs first = -1;
    for (std::uint32_t i = 1; i <= 8; ++i) {
        TimeMs da = a.next_delay(i), db = b.next_delay(i);
        CV_CHECK_EQ(da, db);
        CV_CHECK(da >= 0 && da <= a.backoff_ceiling(i));
        if (first < 0) first = da; else if (da != first) varied = true;
    }
    CV_CHECK(varied);
}

CV_TEST(retry_decisions) {
    RetryPolicy p({100, 1000, 3, 5});
    CV_CHECK(p.decide(1, ErrorCode::transport_error).retry);
    CV_CHECK(p.decide(2, ErrorCode::transport_error).retry);
    CV_CHECK(!p.decide(3, ErrorCode::transport_error).retry);   // attempts exhausted
    CV_CHECK(!p.decide(1, ErrorCode::integrity_failure).retry);
    CV_CHECK(!p.decide(1, ErrorCode::invalid_argument).retry);
}

CV_TEST(mock_transport_server_dedupes_by_key) {
    auto server = std::make_shared<MockSyncServer>();
    MockSyncTransport t(server);
    auto op = make_op(dev(), std::nullopt);
    auto r1 = t.push({op});
    auto r2 = t.push({op});
    CV_REQUIRE(r1.ok() && r2.ok());
    CV_CHECK((*r1)[0].status == PushStatus::accepted);
    CV_CHECK((*r2)[0].status == PushStatus::duplicate);
    CV_CHECK_EQ(server->log_size(), 1u);
    t.set_offline(true);
    CV_CHECK_EQ(t.push({op}).code(), ErrorCode::transport_error);
    CV_CHECK_EQ(t.pull("").code(), ErrorCode::transport_error);
    t.set_offline(false);
    t.fail_next_pulls(1);
    CV_CHECK(!t.pull("").ok());
    auto p = t.pull("");
    CV_REQUIRE(p.ok());
    CV_CHECK_EQ(p->operations.size(), 1u);
    CV_CHECK_EQ(p->next_cursor, "1");
    CV_CHECK_EQ(t.pull("1")->operations.size(), 0u);
    CV_CHECK_EQ(t.pull("zzz").code(), ErrorCode::invalid_argument);
}

CV_TEST_MAIN()
