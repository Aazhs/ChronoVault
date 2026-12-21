#include "chronovault/graph/version_tree.h"
#include "chronovault/integrity.h"
#include "chronovault/uuid.h"
#include "test_harness.h"

using namespace chronovault;
using namespace chronovault::graph;

namespace {

VersionTree make() { return VersionTree::create_root().value(); }

std::string add(VersionTree& t, const std::string& label = "x") {
    NewVersion n;
    n.label = label;
    auto r = t.add_version(n);
    CV_CHECK(r.ok());
    return r.ok() ? r->version.id : std::string();
}

std::string add_on(VersionTree& t, const std::string& parent, const std::string& branch) {
    NewVersion n;
    n.parent_ids = {parent};
    n.branch_id = branch;
    auto r = t.add_version(n);
    CV_CHECK(r.ok());
    return r.ok() ? r->version.id : std::string();
}

std::string lca_of(const VersionTree& t, const std::string& a, const std::string& b) {
    auto r = t.lowest_common_ancestor(a, b);
    CV_CHECK(r.ok());
    return r.ok() ? r.value() : std::string();
}

}  // namespace

CV_TEST(root_creation) {
    auto t = make();
    CV_CHECK_EQ(t.version_count(), std::size_t{1});
    CV_CHECK(t.validate().ok());
    auto branches = t.list_branches();
    CV_REQUIRE(branches.size() == 1);
    CV_CHECK_EQ(branches[0].name, std::string("main"));
    CV_CHECK(branches[0].origin == BranchOrigin::main);
    CV_CHECK_EQ(branches[0].head_version_id, t.root_id());
    CV_CHECK_EQ(t.head_version_id(), t.root_id());
    CV_CHECK_EQ(t.head_version().lamport, std::uint64_t{0});
    CV_CHECK(t.head_version().parent_ids.empty());
    CV_CHECK(!t.is_detached());

    RootOptions bad;
    bad.branch_name = "";
    CV_CHECK(VersionTree::create_root(bad).code() == ErrorCode::invalid_argument);
    bad.branch_name = std::string(129, 'a');
    CV_CHECK(VersionTree::create_root(bad).code() == ErrorCode::invalid_argument);
}

CV_TEST(linear_history_and_lookup) {
    auto t = make();
    std::string root = t.root_id();
    std::string a = add(t, "a"), b = add(t, "b"), c = add(t, "c");
    CV_CHECK_EQ(t.version_count(), std::size_t{4});
    CV_CHECK_EQ(t.head_version_id(), c);
    CV_CHECK_EQ(t.find_version(b)->parent_ids.front(), a);
    CV_CHECK_EQ(t.find_version(c)->lamport, std::uint64_t{3});
    CV_CHECK_EQ(t.current_branch().head_version_id, c);
    CV_CHECK(t.find_version("nope") == nullptr);
    CV_CHECK(t.get_version("nope").code() == ErrorCode::not_found);
    CV_CHECK(t.list_branches().size() == 1);  // no auto-branch on a plain commit
    auto kids = t.children(root);
    CV_REQUIRE(kids.ok());
    CV_CHECK(*kids == std::vector<std::string>{a});
    auto anc = t.ancestors(c);
    CV_REQUIRE(anc.ok());
    CV_CHECK(*anc == (std::vector<std::string>{b, a, root}));
    int seen = 0;
    CV_CHECK(t.for_each_ancestor(c, [&](const Version&) { return ++seen < 2; }).ok());
    CV_CHECK_EQ(seen, 2);
    CV_CHECK(t.validate().ok());
}

CV_TEST(branching_and_lca) {
    auto t = make();
    std::string root = t.root_id();
    std::string main_id = t.current_branch_id();
    std::string a = add(t, "a");
    auto feat = t.create_branch("feature");
    CV_REQUIRE(feat.ok());
    CV_CHECK_EQ(feat->head_version_id, a);
    CV_CHECK(feat->origin == BranchOrigin::user);
    CV_CHECK(t.create_branch("feature").code() == ErrorCode::already_exists);
    CV_CHECK(t.create_branch("x", "missing").code() == ErrorCode::not_found);
    CV_CHECK(t.create_branch("y", {}, BranchOrigin::main).code() == ErrorCode::invalid_argument);
    CV_CHECK(t.create_branch("c", {}, BranchOrigin::conflict).ok());

    std::string m1 = add(t, "m1");  // main continues
    std::string f1 = add_on(t, a, feat->id);  // feature from a (head == a, so advances)
    std::string f2 = add_on(t, f1, feat->id);
    CV_CHECK_EQ(t.find_branch(feat->id)->head_version_id, f2);
    CV_CHECK_EQ(t.find_branch(main_id)->head_version_id, m1);

    auto lca = t.lowest_common_ancestor(m1, f2);
    CV_REQUIRE(lca.ok());
    CV_CHECK_EQ(*lca, a);
    CV_CHECK_EQ(lca_of(t, a, f2), a);
    CV_CHECK_EQ(lca_of(t, f2, f2), f2);
    CV_CHECK_EQ(lca_of(t, root, f2), root);
    CV_CHECK(t.lowest_common_ancestor(m1, "zzz").code() == ErrorCode::not_found);

    CV_CHECK(*t.is_ancestor(a, f2));
    CV_CHECK(*t.is_ancestor(a, a));
    CV_CHECK(!*t.is_ancestor(f2, a));
    CV_CHECK(!*t.is_ancestor(m1, f2));
    CV_CHECK(*t.is_ancestor(root, m1));

    auto path = t.path_between(m1, f2);
    CV_REQUIRE(path.ok());
    CV_CHECK(*path == (std::vector<std::string>{m1, a, f1, f2}));
    auto self_path = t.path_between(a, a);
    CV_REQUIRE(self_path.ok());
    CV_CHECK(*self_path == std::vector<std::string>{a});

    auto rel = t.relate(m1, f2);
    CV_REQUIRE(rel.ok());
    CV_CHECK_EQ(rel->common_ancestor_id, a);
    CV_CHECK_EQ(rel->distance_from, std::size_t{1});
    CV_CHECK_EQ(rel->distance_to, std::size_t{2});
    CV_CHECK_EQ(rel->distance, std::size_t{3});
    CV_CHECK(rel->from_branch_ids == std::vector<std::string>{main_id});
    CV_CHECK(rel->to_branch_ids == std::vector<std::string>{feat->id});
    auto both = t.branches_containing(a);
    CV_REQUIRE(both.ok());
    CV_CHECK(both->size() == 3);  // main, feature and the conflict branch (created at a)
    CV_CHECK(t.validate().ok());
}

CV_TEST(checkout_and_auto_branch_on_divergent_commit) {
    auto t = make();
    std::string main_id = t.current_branch_id();
    std::string a = add(t, "a"), b = add(t, "b");
    auto co = t.checkout_version(a);
    CV_REQUIRE(co.ok());
    CV_CHECK_EQ(t.head_version_id(), a);
    CV_CHECK(t.is_detached());
    CV_CHECK_EQ(t.current_branch_id(), main_id);
    CV_CHECK(t.checkout_version("nope").code() == ErrorCode::not_found);

    NewVersion n;
    n.label = "diverge";
    auto r = t.add_version(n);  // parent defaults to head (a)
    CV_REQUIRE(r.ok());
    CV_REQUIRE(r->created_branch.has_value());
    CV_CHECK(r->created_branch->origin == BranchOrigin::user);
    CV_CHECK_EQ(r->created_branch->name, "branch-" + r->version.id.substr(0, 8));
    CV_CHECK_EQ(*r->created_branch->base_version_id, a);
    CV_CHECK_EQ(r->version.branch_id, r->created_branch->id);
    CV_CHECK_EQ(t.find_branch(main_id)->head_version_id, b);  // history preserved
    CV_CHECK_EQ(t.current_branch_id(), r->created_branch->id);
    CV_CHECK_EQ(t.head_version_id(), r->version.id);
    CV_CHECK(!t.is_detached());
    CV_CHECK_EQ(t.list_branches().size(), std::size_t{2});

    // checkout_branch by name and id, and by checking out a branch head version.
    auto cb = t.checkout_branch("main");
    CV_REQUIRE(cb.ok());
    CV_CHECK_EQ(t.head_version_id(), b);
    CV_CHECK_EQ(t.current_branch_id(), main_id);
    CV_CHECK(t.checkout_branch(r->created_branch->id).ok());
    CV_CHECK_EQ(t.head_version_id(), r->version.id);
    CV_CHECK(t.checkout_branch("missing").code() == ErrorCode::not_found);
    CV_CHECK(t.checkout_version(b).ok());
    CV_CHECK_EQ(t.current_branch_id(), main_id);  // b is main's head
    CV_CHECK(t.validate().ok());
}

CV_TEST(insert_rejections) {
    auto t = make();
    std::string root = t.root_id();
    std::string a = add(t);

    NewVersion n;
    n.version_id = a;
    n.parent_ids = {root};
    CV_CHECK(t.add_version(n).code() == ErrorCode::already_exists);

    n = {};
    n.parent_ids = {new_id()};
    CV_CHECK(t.add_version(n).code() == ErrorCode::not_found);

    n = {};
    n.version_id = new_id();
    n.parent_ids = {n.version_id};
    CV_CHECK(t.add_version(n).code() == ErrorCode::cycle_detected);

    n = {};
    n.parent_ids = {a};
    n.lamport = 1;  // must be > 1
    CV_CHECK(t.add_version(n).code() == ErrorCode::invalid_argument);
    n.lamport = 2;
    CV_CHECK(t.add_version(n).ok());

    n = {};
    n.parent_ids = {a, a};
    CV_CHECK(t.add_version(n).code() == ErrorCode::invalid_argument);
    n.parent_ids = {a, root, a};
    CV_CHECK(t.add_version(n).code() == ErrorCode::invalid_argument);

    n = {};
    n.branch_id = new_id();
    CV_CHECK(t.add_version(n).code() == ErrorCode::not_found);

    n = {};
    n.version_id = "not-a-uuid";
    CV_CHECK(t.add_version(n).code() == ErrorCode::invalid_argument);
    CV_CHECK(t.validate().ok());
}

CV_TEST(merge_version_with_two_parents) {
    auto t = make();
    std::string a = add(t, "a");
    auto feat = t.create_branch("feat");
    CV_REQUIRE(feat.ok());
    std::string m1 = add(t, "m1");
    std::string f1 = add_on(t, a, feat->id);
    NewVersion n;
    n.parent_ids = {m1, f1};
    n.branch_id = t.find_branch_by_name("main")->id;
    auto r = t.add_version(n);
    CV_REQUIRE(r.ok());
    CV_CHECK_EQ(r->version.parent_ids.size(), std::size_t{2});
    CV_CHECK_EQ(r->version.lamport, std::uint64_t{3});
    CV_CHECK_EQ(lca_of(t, r->version.id, f1), f1);
    CV_CHECK_EQ(lca_of(t, m1, f1), a);
    CV_CHECK(*t.is_ancestor(f1, r->version.id));
    CV_CHECK(t.validate().ok());
    // After the merge, feat's head is reachable from main: deletable.
    CV_CHECK(t.delete_branch(feat->id).ok());
}

CV_TEST(branch_delete_rules) {
    auto t = make();
    std::string main_id = t.current_branch_id();
    std::string a = add(t, "a");
    auto reachable = t.create_branch("merged-already");  // at a, reachable from main
    CV_REQUIRE(reachable.ok());
    std::string b = add(t, "b");
    (void)b;
    CV_CHECK(t.delete_branch(main_id).code() == ErrorCode::invalid_state);  // current branch
    CV_CHECK(t.delete_branch("missing").code() == ErrorCode::not_found);

    // Unique work: a branch with its own commit cannot be dropped.
    auto uniq = t.create_branch("unique");
    CV_REQUIRE(uniq.ok());
    CV_CHECK(t.checkout_branch("unique").ok());
    std::string u1 = add(t, "u1");
    CV_CHECK_EQ(t.find_branch(uniq->id)->head_version_id, u1);
    CV_CHECK(t.checkout_branch("main").ok());
    CV_CHECK(t.delete_branch(uniq->id).code() == ErrorCode::invalid_state);
    CV_CHECK(t.find_branch_by_name("unique") != nullptr);

    CV_CHECK(t.delete_branch(reachable->id).ok());
    CV_CHECK(t.find_branch_by_name("merged-already") == nullptr);
    CV_CHECK(t.find_version(a) != nullptr);  // history intact
    CV_CHECK(t.is_archived(reachable->id));
    CV_CHECK(t.delete_branch(reachable->id).code() == ErrorCode::not_found);
    CV_CHECK(t.checkout_branch(reachable->id).code() == ErrorCode::not_found);
    CV_CHECK(t.create_branch("merged-already").ok());  // name freed
    CV_CHECK(t.validate().ok());
}

CV_TEST(import_version_integrity) {
    auto t = make();
    std::string a = add(t, "a");
    std::string main_id = t.current_branch_id();

    Version v;
    v.id = new_id();
    v.parent_ids = {a};
    v.branch_id = main_id;
    v.lamport = 5;
    v.created_at = now_rfc3339();

    // Missing parent.
    Version missing = v;
    missing.parent_ids = {new_id()};
    CV_CHECK(t.import_version(missing).code() == ErrorCode::integrity_failure);
    // Bad lamport.
    Version low = v;
    low.lamport = 1;
    CV_CHECK(t.import_version(low).code() == ErrorCode::integrity_failure);
    // Second root.
    Version root2 = v;
    root2.parent_ids.clear();
    CV_CHECK(t.import_version(root2).code() == ErrorCode::integrity_failure);
    // Self parent.
    Version self = v;
    self.parent_ids = {self.id};
    CV_CHECK(t.import_version(self).code() == ErrorCode::cycle_detected);
    // Unknown branch without description.
    Version nb = v;
    nb.branch_id = new_id();
    CV_CHECK(t.import_version(nb).code() == ErrorCode::integrity_failure);
    CV_CHECK_EQ(t.version_count(), std::size_t{2});

    // Good import: fast-forwards main, leaves checked-out head alone.
    std::string head_before = t.head_version_id();
    auto ok = t.import_version(v);
    CV_REQUIRE(ok.ok());
    CV_CHECK(*ok);
    CV_CHECK_EQ(t.find_branch(main_id)->head_version_id, v.id);
    CV_CHECK_EQ(t.head_version_id(), head_before);
    // Idempotent re-import; conflicting content rejected.
    CV_CHECK(!*t.import_version(v));
    Version changed = v;
    changed.label = "different";
    CV_CHECK(t.import_version(changed).code() == ErrorCode::integrity_failure);

    // New remote branch described alongside its version.
    Version rv;
    rv.id = new_id();
    rv.parent_ids = {a};
    rv.branch_id = new_id();
    rv.lamport = 2;
    rv.created_at = now_rfc3339();
    Branch rb;
    rb.id = rv.branch_id;
    rb.name = "remote-branch";
    rb.head_version_id = rv.id;
    rb.base_version_id = a;
    rb.origin = BranchOrigin::conflict;
    rb.created_at = rv.created_at;
    CV_CHECK(t.import_version(rv, rb).ok());
    CV_CHECK(t.find_branch_by_name("remote-branch") != nullptr);

    // import_branch: unknown head rejected, new branch accepted.
    Branch bb;
    bb.id = new_id();
    bb.name = "bb";
    bb.head_version_id = new_id();
    bb.created_at = now_rfc3339();
    CV_CHECK(t.import_branch(bb).code() == ErrorCode::integrity_failure);
    bb.head_version_id = a;
    CV_CHECK(*t.import_branch(bb));
    bb.id = new_id();
    CV_CHECK(t.import_branch(bb).code() == ErrorCode::already_exists);  // name clash
    CV_CHECK(t.validate().ok());
}

CV_TEST(json_roundtrip) {
    auto t = make();
    std::string a = add(t, "a");
    add(t, "b");
    CV_CHECK(t.checkout_version(a).ok());
    add(t, "diverge");
    auto extra = t.create_branch("tmp", a);
    CV_REQUIRE(extra.ok());
    CV_CHECK(t.delete_branch(extra->id).ok());

    Json j = t.to_json();
    auto text = j.dump();
    auto parsed = parse_json(text);
    CV_REQUIRE(parsed.ok());
    auto back = VersionTree::from_json(*parsed);
    CV_REQUIRE(back.ok());
    CV_CHECK(back->validate().ok());
    CV_CHECK(back->to_json() == j);
    CV_CHECK_EQ(back->head_version_id(), t.head_version_id());
    CV_CHECK_EQ(back->current_branch_id(), t.current_branch_id());
    CV_CHECK_EQ(back->version_count(), t.version_count());
    CV_CHECK(back->is_archived(extra->id));
    CV_CHECK_EQ(back->list_branches().size(), t.list_branches().size());
}

CV_TEST(json_corruption_rejected) {
    auto t = make();
    std::string a = add(t, "a");
    std::string b = add(t, "b");
    std::string root = t.root_id();
    Json good = t.to_json();
    CV_CHECK(VersionTree::from_json(good).ok());

    CV_CHECK(VersionTree::from_json(Json::array()).code() == ErrorCode::serialization_error);
    {
        Json j = good;
        j.erase("versions");
        CV_CHECK(VersionTree::from_json(j).code() == ErrorCode::serialization_error);
    }
    {
        Json j = good;
        j["format_version"] = 99;
        CV_CHECK(VersionTree::from_json(j).code() == ErrorCode::unsupported);
    }
    {  // missing parent
        Json j = good;
        j["versions"][2]["parent_ids"] = Json::array({new_id()});
        CV_CHECK(VersionTree::from_json(j).code() == ErrorCode::integrity_failure);
    }
    {  // cycle: root's parent is its own descendant, plus a made root-less -> exactly-one-root error comes first
        Json j = good;
        j["versions"][0]["parent_ids"] = Json::array({b});
        CV_CHECK(!VersionTree::from_json(j).ok());
        // keep a root, introduce a 2-cycle between a and b
        Json k = good;
        k["versions"][1]["parent_ids"] = Json::array({root, b});
        CV_CHECK(VersionTree::from_json(k).code() == ErrorCode::cycle_detected);
    }
    {  // self parent
        Json j = good;
        j["versions"][1]["parent_ids"] = Json::array({a});
        CV_CHECK(VersionTree::from_json(j).code() == ErrorCode::cycle_detected);
    }
    {  // lamport not increasing
        Json j = good;
        j["versions"][2]["lamport"] = 1;
        CV_CHECK(VersionTree::from_json(j).code() == ErrorCode::integrity_failure);
    }
    {  // duplicate version id
        Json j = good;
        j["versions"].push_back(good["versions"][1]);
        CV_CHECK(VersionTree::from_json(j).code() == ErrorCode::already_exists);
    }
    {  // branch head missing
        Json j = good;
        j["branches"][0]["head_version_id"] = new_id();
        CV_CHECK(VersionTree::from_json(j).code() == ErrorCode::integrity_failure);
    }
    {  // version references unknown branch
        Json j = good;
        j["versions"][1]["branch_id"] = new_id();
        CV_CHECK(VersionTree::from_json(j).code() == ErrorCode::integrity_failure);
    }
    {  // duplicate branch name
        Json j = good;
        Json dup = good["branches"][0];
        dup["id"] = new_id();
        j["branches"].push_back(dup);
        CV_CHECK(VersionTree::from_json(j).code() == ErrorCode::already_exists);
    }
    {  // bad head / current branch
        Json j = good;
        j["head_version_id"] = new_id();
        CV_CHECK(VersionTree::from_json(j).code() == ErrorCode::integrity_failure);
        Json k = good;
        k["current_branch_id"] = new_id();
        CV_CHECK(VersionTree::from_json(k).code() == ErrorCode::integrity_failure);
    }
    {  // shuffled version order is accepted (topologically re-sorted)
        Json j = good;
        std::swap(j["versions"][0], j["versions"][2]);
        auto r = VersionTree::from_json(j);
        CV_REQUIRE(r.ok());
        CV_CHECK_EQ(r->root_id(), root);
    }
}

// ---- CV-14 hash chain ----------------------------------------------------------

CV_TEST(every_version_is_hashed_and_chained) {
    auto t = make();
    std::string a = add(t, "a");
    std::string b = add(t, "b");
    const Version* va = t.find_version(a);
    const Version* vb = t.find_version(b);
    CV_REQUIRE(va && vb && va->version_hash && vb->version_hash);
    CV_CHECK_EQ(*vb->version_hash, compute_version_hash(*vb, {*va->version_hash}));
    CV_CHECK(t.verify_chain().ok());
    CV_CHECK_EQ(t.to_json()["format_version"].get<int>(), 2);
}

CV_TEST(add_version_rejects_wrong_claim_without_side_effects) {
    auto t = make();
    add(t, "a");
    auto before = t.to_json();
    NewVersion n;
    n.operation_id = new_id();
    n.operation_hash = "sha256:" + std::string(64, '0');
    n.expected_version_hash = "sha256:" + std::string(64, 'f');
    CV_CHECK(t.add_version(n).code() == ErrorCode::integrity_failure);
    CV_CHECK_EQ(t.to_json(), before);
    n.operation_hash = std::string("not-a-hash");
    n.expected_version_hash.reset();
    CV_CHECK(t.add_version(n).code() == ErrorCode::invalid_argument);
}

CV_TEST(import_verifies_claimed_hash) {
    auto t = make();
    std::string a = add(t, "a");
    Version v;
    v.id = new_id();
    v.parent_ids = {a};
    v.branch_id = t.current_branch_id();
    v.lamport = 10;
    v.created_at = now_rfc3339();
    v.operation_id = new_id();
    v.operation_hash = "sha256:" + std::string(64, '3');
    Version forged = v;
    forged.version_hash = "sha256:" + std::string(64, '4');
    CV_CHECK(t.import_version(forged).code() == ErrorCode::integrity_failure);
    CV_CHECK(!t.has_version(v.id));
    auto good = t.expected_version_hash(v);
    CV_REQUIRE(good.ok());
    v.version_hash = *good;
    CV_CHECK(t.import_version(v).value());
    // Re-import without hash fields is still recognised as identical.
    Version bare = v;
    bare.version_hash.reset();
    bare.operation_hash.reset();
    CV_CHECK(!t.import_version(bare).value());
}

CV_TEST(load_detects_any_rewritten_history) {
    auto t = make();
    std::string a = add(t, "a");
    add(t, "b");
    const Json good = t.to_json();
    CV_CHECK(VersionTree::from_json(good).ok());
    {  // changed lamport in the middle
        Json j = good;
        j["versions"][1]["lamport"] = 5;
        CV_CHECK(VersionTree::from_json(j).code() == ErrorCode::integrity_failure);
    }
    {  // changed operation hash
        Json j = good;
        j["versions"][2]["operation_hash"] = "sha256:" + std::string(64, '9');
        CV_CHECK(VersionTree::from_json(j).code() == ErrorCode::integrity_failure);
    }
    {  // stripped hash in format 2
        Json j = good;
        j["versions"][2].erase("version_hash");
        CV_CHECK(VersionTree::from_json(j).code() == ErrorCode::integrity_failure);
    }
    {  // labels are display-only and may change
        Json j = good;
        j["versions"][1]["label"] = "renamed";
        CV_CHECK(VersionTree::from_json(j).ok());
    }
}

CV_TEST(legacy_format_is_upgraded_on_load) {
    auto t = make();
    add(t, "a");
    add(t, "b");
    Json legacy = t.to_json();
    legacy["format_version"] = 1;
    for (auto& v : legacy["versions"]) {
        v.erase("version_hash");
        v.erase("operation_hash");
    }
    auto loaded = VersionTree::from_json(legacy);
    CV_REQUIRE(loaded.ok());
    CV_CHECK(loaded->verify_chain().ok());
    CV_CHECK_EQ(loaded->to_json()["versions"], t.to_json()["versions"]);
}

CV_TEST_MAIN()
