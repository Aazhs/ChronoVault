#include "chronovault/graph/version_tree.h"
#include "test_harness.h"

#include <chrono>

using namespace chronovault;
using namespace chronovault::graph;

CV_TEST(large_linear_history) {
    auto t = VersionTree::create_root().value();
    const std::string root = t.root_id();
    constexpr int kN = 100000;
    std::string mid;
    for (int i = 0; i < kN; ++i) {
        NewVersion n;
        auto r = t.add_version(n);
        CV_REQUIRE(r.ok());
        if (i == kN / 2) mid = r->version.id;
    }
    CV_CHECK_EQ(t.version_count(), std::size_t(kN + 1));
    const std::string head = t.head_version_id();

    auto start = std::chrono::steady_clock::now();
    auto lca = t.lowest_common_ancestor(root, head);
    auto lca2 = t.lowest_common_ancestor(mid, head);
    auto anc = t.is_ancestor(root, head);
    auto not_anc = t.is_ancestor(head, root);
    auto rel = t.relate(mid, head);
    for (int i = 0; i < 1000; ++i) CV_CHECK(t.find_version(mid) != nullptr);
    double ms = std::chrono::duration<double, std::milli>(std::chrono::steady_clock::now() - start).count();

    CV_REQUIRE(lca.ok() && lca2.ok() && anc.ok() && not_anc.ok() && rel.ok());
    CV_CHECK_EQ(*lca, root);
    CV_CHECK_EQ(*lca2, mid);
    CV_CHECK(*anc);
    CV_CHECK(!*not_anc);
    CV_CHECK_EQ(rel->distance, std::size_t(kN - kN / 2 - 1));
    std::printf("  graph queries on %d versions: %.1f ms\n", kN, ms);
    CV_CHECK(ms < 1000.0);

    CV_CHECK(t.validate().ok());
    auto back = VersionTree::from_json(t.to_json());
    CV_REQUIRE(back.ok());
    CV_CHECK_EQ(back->version_count(), t.version_count());
}

CV_TEST_MAIN()
