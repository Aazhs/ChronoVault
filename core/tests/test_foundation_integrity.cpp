// CV-14 canonical hashing. The golden vectors freeze the encoding: they were
// cross-checked with an independent implementation (Python hashlib) and must
// never change; a new encoding needs a new header ("cvop2", "cvversion2").
#include "chronovault/integrity.h"
#include "test_harness.h"

using namespace chronovault;

namespace {
Operation golden_op() {
    Operation op;
    op.id = "0b6b6a6c-6f5e-4c1a-9d2e-3f4a5b6c7d8e";
    op.workspace_id = "11111111-2222-4333-8444-555555555555";
    op.device_id = "aaaaaaaa-0000-4000-8000-000000000001";
    op.kind = OperationKind::rename;
    op.path = "docs/a.md";
    op.new_path = "docs/b.md";
    op.version_id = "9f8e7d6c-5b4a-4392-8170-6e5d4c3b2a19";
    op.before_hash = "sha256:" + std::string(64, 'a');
    op.after_hash = op.before_hash;
    op.lamport = 42;
    op.created_at = "2026-12-21T10:00:00.000Z";
    op.idempotency_key = "aaaaaaaa-0000-4000-8000-000000000001:42";
    return op;
}
}  // namespace

CV_TEST(operation_hash_golden_vector) {
    CV_CHECK_EQ(operation_hash(golden_op()),
                std::string("sha256:80e69e579c2824295a5e2f6a3e07c5b81a1df2216204ac46f025d8821e109105"));
}

CV_TEST(version_hash_golden_vector) {
    Operation op = golden_op();
    Version v;
    v.id = op.version_id;
    v.lamport = 42;
    v.operation_id = op.id;
    v.operation_hash = operation_hash(op);
    CV_CHECK_EQ(compute_version_hash(v, {"sha256:" + std::string(64, 'b')}),
                std::string("sha256:ac8236b6a1d2b756104cd54823ae3a8109b363e433d0691d84691ac62c7de376"));
}

CV_TEST(operation_hash_covers_every_field_but_its_version_hash) {
    const std::string base = operation_hash(golden_op());
    auto differs = [&](auto mutate) {
        Operation o = golden_op();
        mutate(o);
        return operation_hash(o) != base;
    };
    CV_CHECK(differs([](Operation& o) { o.id = "0b6b6a6c-6f5e-4c1a-9d2e-3f4a5b6c7d8f"; }));
    CV_CHECK(differs([](Operation& o) { o.workspace_id = "11111111-2222-4333-8444-555555555556"; }));
    CV_CHECK(differs([](Operation& o) { o.device_id = "aaaaaaaa-0000-4000-8000-000000000002"; }));
    CV_CHECK(differs([](Operation& o) { o.kind = OperationKind::move; }));
    CV_CHECK(differs([](Operation& o) { o.path = "docs/c.md"; }));
    CV_CHECK(differs([](Operation& o) { o.new_path.reset(); }));
    CV_CHECK(differs([](Operation& o) { o.parent_version_id = "9f8e7d6c-5b4a-4392-8170-6e5d4c3b2a18"; }));
    CV_CHECK(differs([](Operation& o) { o.version_id = "9f8e7d6c-5b4a-4392-8170-6e5d4c3b2a18"; }));
    CV_CHECK(differs([](Operation& o) { o.before_hash.reset(); }));
    CV_CHECK(differs([](Operation& o) { o.after_hash = "sha256:" + std::string(64, 'c'); }));
    CV_CHECK(differs([](Operation& o) { o.restore_from_version_id = "9f8e7d6c-5b4a-4392-8170-6e5d4c3b2a18"; }));
    CV_CHECK(differs([](Operation& o) { o.reverts_operation_id = "9f8e7d6c-5b4a-4392-8170-6e5d4c3b2a18"; }));
    CV_CHECK(differs([](Operation& o) { o.lamport = 43; }));
    CV_CHECK(differs([](Operation& o) { o.created_at = "2026-12-21T10:00:00.001Z"; }));
    CV_CHECK(differs([](Operation& o) { o.idempotency_key += "x"; }));
    CV_CHECK(!differs([](Operation& o) { o.version_hash = "sha256:" + std::string(64, 'd'); }));
}

CV_TEST(length_prefix_prevents_field_boundary_ambiguity) {
    Operation a = golden_op(), b = golden_op();
    a.path = "x";
    a.new_path = "y\nnew_path 1 z";
    b.path = "x";
    b.new_path = "y";
    CV_CHECK(operation_hash(a) != operation_hash(b));
}

CV_TEST(version_hash_ignores_parent_order_label_branch_time) {
    Version v;
    v.id = "9f8e7d6c-5b4a-4392-8170-6e5d4c3b2a19";
    v.lamport = 7;
    std::string p1 = "sha256:" + std::string(64, '1'), p2 = "sha256:" + std::string(64, '2');
    auto h = compute_version_hash(v, {p1, p2});
    CV_CHECK_EQ(compute_version_hash(v, {p2, p1}), h);
    Version w = v;
    w.label = "renamed";
    w.branch_id = "11111111-2222-4333-8444-555555555555";
    w.created_at = "2030-01-01T00:00:00.000Z";
    CV_CHECK_EQ(compute_version_hash(w, {p1, p2}), h);
    CV_CHECK(compute_version_hash(v, {p1}) != h);
    w = v;
    w.lamport = 8;
    CV_CHECK(compute_version_hash(w, {p1, p2}) != h);
}

CV_TEST_MAIN()
