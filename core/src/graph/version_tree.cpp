#include "chronovault/graph/version_tree.h"

#include "chronovault/integrity.h"
#include "chronovault/sha256.h"
#include "chronovault/uuid.h"

#include <algorithm>
#include <deque>
#include <queue>

namespace chronovault::graph {
namespace {

Error err(ErrorCode c, std::string m) { return Error{c, std::move(m)}; }

std::optional<std::string> normalize_id(std::string_view s) {
    auto u = Uuid::parse(s);
    if (!u) return std::nullopt;
    return u->to_string();
}

Status check_name_shape(std::string_view name) {
    if (name.empty() || name.size() > 128) return err(ErrorCode::invalid_argument, "branch name must be 1..128 bytes");
    for (unsigned char c : name)
        if (c < 0x20 || c == 0x7f) return err(ErrorCode::invalid_argument, "branch name contains control characters");
    return {};
}

}  // namespace

// ---- construction ---------------------------------------------------------

Result<VersionTree> VersionTree::create_root(const RootOptions& o) {
    VersionTree t;
    Version v;
    if (o.version_id.empty()) v.id = new_id();
    else if (auto n = normalize_id(o.version_id)) v.id = *n;
    else return err(ErrorCode::invalid_argument, "invalid root version id");
    Branch b;
    if (o.branch_id.empty()) b.id = new_id();
    else if (auto n = normalize_id(o.branch_id)) b.id = *n;
    else return err(ErrorCode::invalid_argument, "invalid main branch id");
    if (auto s = check_name_shape(o.branch_name); !s.ok()) return s.error();
    if (o.manifest_id && !Uuid::is_valid(*o.manifest_id)) return err(ErrorCode::invalid_argument, "invalid manifest id");

    std::string ts = o.created_at.empty() ? now_rfc3339() : o.created_at;
    v.branch_id = b.id;
    v.manifest_id = o.manifest_id;
    v.label = o.label;
    v.lamport = 0;
    v.created_at = ts;
    v.version_hash = compute_version_hash(v, {});
    b.name = o.branch_name;
    b.head_version_id = v.id;
    b.origin = BranchOrigin::main;
    b.created_at = ts;

    t.insert_node(v);
    t.branch_index_[b.id] = 0;
    t.branch_names_[b.name] = 0;
    t.head_id_ = v.id;
    t.current_branch_id_ = b.id;
    t.branches_.push_back(std::move(b));
    return t;
}

std::uint32_t VersionTree::insert_node(const Version& v) {
    Node n;
    n.version = v;
    for (const auto& p : v.parent_ids) n.parent[n.parent_count++] = index_.at(p);
    auto i = static_cast<std::uint32_t>(nodes_.size());
    for (std::uint8_t k = 0; k < n.parent_count; ++k) nodes_[n.parent[k]].children.push_back(i);
    index_.emplace(v.id, i);
    nodes_.push_back(std::move(n));
    return i;
}

// ---- lookup ---------------------------------------------------------------

Result<std::uint32_t> VersionTree::idx(std::string_view id) const {
    auto it = index_.find(std::string(id));
    if (it == index_.end()) return err(ErrorCode::not_found, "unknown version: " + std::string(id));
    return it->second;
}

const Version* VersionTree::find_version(std::string_view id) const {
    auto it = index_.find(std::string(id));
    return it == index_.end() ? nullptr : &nodes_[it->second].version;
}

Result<Version> VersionTree::get_version(std::string_view id) const {
    if (auto* v = find_version(id)) return *v;
    return err(ErrorCode::not_found, "unknown version: " + std::string(id));
}

const Branch* VersionTree::find_branch(std::string_view id) const {
    auto it = branch_index_.find(std::string(id));
    return it == branch_index_.end() ? nullptr : &branches_[it->second];
}

const Branch* VersionTree::find_branch_by_name(std::string_view name) const {
    auto it = branch_names_.find(std::string(name));
    return it == branch_names_.end() ? nullptr : &branches_[it->second];
}

Result<Branch> VersionTree::get_branch(std::string_view id_or_name) const {
    if (auto* b = find_branch(id_or_name); b && !is_archived(b->id)) return *b;
    if (auto* b = find_branch_by_name(id_or_name)) return *b;
    return err(ErrorCode::not_found, "unknown branch: " + std::string(id_or_name));
}

std::vector<Branch> VersionTree::list_branches() const {
    std::vector<Branch> out;
    for (const auto& b : branches_)
        if (!is_archived(b.id)) out.push_back(b);
    return out;
}

Status VersionTree::check_branch_name(std::string_view name, std::string_view ignore_id) const {
    CV_RETURN_IF_ERROR(check_name_shape(name));
    auto it = branch_names_.find(std::string(name));
    if (it != branch_names_.end() && branches_[it->second].id != ignore_id)
        return err(ErrorCode::already_exists, "branch name already exists: " + std::string(name));
    return {};
}

// ---- mutation -------------------------------------------------------------

Result<AddVersionResult> VersionTree::add_version(const NewVersion& req) {
    std::string id;
    if (req.version_id.empty()) id = new_id();
    else if (auto n = normalize_id(req.version_id)) id = *n;
    else return err(ErrorCode::invalid_argument, "invalid version id");

    std::vector<std::string> parents;
    if (req.parent_ids.empty()) parents.push_back(head_id_);
    for (const auto& p : req.parent_ids) {
        auto n = normalize_id(p);
        if (!n) return err(ErrorCode::invalid_argument, "invalid parent id: " + p);
        parents.push_back(*n);
    }
    if (parents.size() > 2) return err(ErrorCode::invalid_argument, "a version has at most 2 parents");
    if (parents.size() == 2 && parents[0] == parents[1]) return err(ErrorCode::invalid_argument, "duplicate parent");
    for (const auto& p : parents)
        if (p == id) return err(ErrorCode::cycle_detected, "version cannot be its own parent");
    if (index_.count(id)) return err(ErrorCode::already_exists, "version already exists: " + id);

    std::uint64_t max_parent_lamport = 0;
    for (const auto& p : parents) {
        const Version* pv = find_version(p);
        if (!pv) return err(ErrorCode::not_found, "unknown parent version: " + p);
        max_parent_lamport = std::max(max_parent_lamport, pv->lamport);
    }
    std::uint64_t lamport = req.lamport == 0 ? max_parent_lamport + 1 : req.lamport;
    if (lamport <= max_parent_lamport)
        return err(ErrorCode::invalid_argument, "lamport must be greater than every parent's lamport");

    std::string branch_id = req.branch_id.empty() ? current_branch_id_ : req.branch_id;
    auto bit = branch_index_.find(branch_id);
    if (bit == branch_index_.end() || is_archived(branch_id))
        return err(ErrorCode::not_found, "unknown branch: " + branch_id);
    std::size_t bidx = bit->second;
    if (req.manifest_id && !Uuid::is_valid(*req.manifest_id)) return err(ErrorCode::invalid_argument, "invalid manifest id");
    if (req.operation_id && !Uuid::is_valid(*req.operation_id)) return err(ErrorCode::invalid_argument, "invalid operation id");

    if (req.operation_hash && !is_valid_content_hash(*req.operation_hash))
        return err(ErrorCode::invalid_argument, "invalid operation hash");

    // CV-14: the hash depends only on fields known now, so a wrong claim is
    // rejected before anything (branch, head) changes.
    Version hashed;
    hashed.id = id;
    hashed.parent_ids = parents;
    hashed.operation_id = req.operation_id;
    hashed.operation_hash = req.operation_hash;
    hashed.lamport = lamport;
    auto vhash = expected_version_hash(hashed);
    CV_RETURN_IF_ERROR(vhash);
    if (req.expected_version_hash && *req.expected_version_hash != *vhash)
        return err(ErrorCode::integrity_failure, "version " + id + ": hash does not match its claimed version_hash");

    std::string ts = req.created_at.empty() ? now_rfc3339() : req.created_at;
    AddVersionResult result;

    if (branches_[bidx].head_version_id != parents[0]) {
        // Divergent history: preserve it on a new branch instead of overwriting.
        std::string name = "branch-" + id.substr(0, 8);
        for (int n = 2; branch_names_.count(name); ++n) name = "branch-" + id.substr(0, 8) + "-" + std::to_string(n);
        Branch nb;
        nb.id = new_id();
        nb.name = name;
        nb.head_version_id = id;
        nb.base_version_id = parents[0];
        nb.origin = BranchOrigin::user;
        nb.created_at = ts;
        branch_id = nb.id;
        bidx = branches_.size();
        branch_index_[nb.id] = bidx;
        branch_names_[nb.name] = bidx;
        result.created_branch = nb;
        branches_.push_back(std::move(nb));
    } else {
        branches_[bidx].head_version_id = id;
    }

    Version v;
    v.id = id;
    v.parent_ids = std::move(parents);
    v.branch_id = branch_id;
    v.operation_id = req.operation_id;
    v.manifest_id = req.manifest_id;
    v.label = req.label;
    v.lamport = lamport;
    v.created_at = ts;
    v.operation_hash = req.operation_hash;
    v.version_hash = *vhash;
    insert_node(v);
    head_id_ = id;
    current_branch_id_ = branch_id;
    result.version = std::move(v);
    return result;
}

Result<Branch> VersionTree::create_branch(std::string_view name, std::string_view from, BranchOrigin origin) {
    if (origin == BranchOrigin::main) return err(ErrorCode::invalid_argument, "origin main is reserved for the root branch");
    CV_RETURN_IF_ERROR(check_branch_name(name));
    std::string from_id = from.empty() ? head_id_ : std::string(from);
    auto vi = idx(from_id);
    CV_RETURN_IF_ERROR(vi);
    Branch b;
    b.id = new_id();
    b.name = std::string(name);
    b.head_version_id = from_id;
    b.base_version_id = from_id;
    b.origin = origin;
    b.created_at = now_rfc3339();
    branch_index_[b.id] = branches_.size();
    branch_names_[b.name] = branches_.size();
    branches_.push_back(b);
    return b;
}

Status VersionTree::delete_branch(std::string_view branch_id) {
    auto* b = find_branch(branch_id);
    if (!b || is_archived(b->id)) return err(ErrorCode::not_found, "unknown branch: " + std::string(branch_id));
    if (b->id == current_branch_id_) return err(ErrorCode::invalid_state, "cannot delete the current branch");
    std::uint32_t head = index_.at(b->head_version_id);
    bool reachable = false;
    for (const auto& o : branches_) {
        if (o.id == b->id || is_archived(o.id)) continue;
        if (reaches(head, index_.at(o.head_version_id))) { reachable = true; break; }
    }
    if (!reachable)
        return err(ErrorCode::invalid_state, "branch head is not reachable from another branch; refusing to drop history");
    branch_names_.erase(b->name);
    archived_.insert(b->id);
    return {};
}

Result<Version> VersionTree::checkout_version(std::string_view version_id) {
    auto vi = idx(version_id);
    CV_RETURN_IF_ERROR(vi);
    head_id_ = nodes_[*vi].version.id;
    if (current_branch().head_version_id != head_id_) {
        for (const auto& b : branches_) {
            if (!is_archived(b.id) && b.head_version_id == head_id_) { current_branch_id_ = b.id; break; }
        }
    }
    return nodes_[*vi].version;
}

Result<Branch> VersionTree::checkout_branch(std::string_view id_or_name) {
    auto b = get_branch(id_or_name);
    CV_RETURN_IF_ERROR(b);
    current_branch_id_ = b->id;
    head_id_ = b->head_version_id;
    return *b;
}

void VersionTree::fast_forward(Branch& b, std::uint32_t version_idx) {
    if (is_archived(b.id)) return;
    if (b.head_version_id == nodes_[version_idx].version.id) return;
    if (reaches(index_.at(b.head_version_id), version_idx)) b.head_version_id = nodes_[version_idx].version.id;
}

Result<bool> VersionTree::import_version(const Version& in, const std::optional<Branch>& new_branch) {
    auto id = normalize_id(in.id);
    if (!id) return err(ErrorCode::integrity_failure, "imported version has an invalid id");
    if (auto it = index_.find(*id); it != index_.end()) {
        Version norm = in;
        norm.id = *id;
        const Version& have = nodes_[it->second].version;
        if (!norm.operation_hash) norm.operation_hash = have.operation_hash;  // absent claims are not a difference
        if (!norm.version_hash) norm.version_hash = have.version_hash;
        if (have == norm) return false;
        return err(ErrorCode::integrity_failure, "version " + *id + " already exists with different content");
    }
    Version v = in;
    v.id = *id;
    if (v.parent_ids.empty()) return err(ErrorCode::integrity_failure, "tree already has a root; imported version has no parents");
    if (v.parent_ids.size() > 2) return err(ErrorCode::integrity_failure, "imported version has more than 2 parents");
    std::uint64_t max_l = 0;
    for (auto& p : v.parent_ids) {
        auto n = normalize_id(p);
        if (!n) return err(ErrorCode::integrity_failure, "imported version has an invalid parent id");
        p = *n;
        if (p == v.id) return err(ErrorCode::cycle_detected, "version cannot be its own parent");
        const Version* pv = find_version(p);
        if (!pv) return err(ErrorCode::integrity_failure, "missing parent " + p + " for imported version " + v.id);
        max_l = std::max(max_l, pv->lamport);
    }
    if (v.parent_ids.size() == 2 && v.parent_ids[0] == v.parent_ids[1])
        return err(ErrorCode::integrity_failure, "duplicate parent");
    if (v.lamport <= max_l) return err(ErrorCode::integrity_failure, "imported version lamport not greater than parents'");
    auto bn = normalize_id(v.branch_id);
    if (!bn) return err(ErrorCode::integrity_failure, "imported version has an invalid branch id");
    v.branch_id = *bn;
    if (v.operation_hash && !is_valid_content_hash(*v.operation_hash))
        return err(ErrorCode::integrity_failure, "imported version has an invalid operation hash");
    auto vhash = expected_version_hash(v);
    CV_RETURN_IF_ERROR(vhash);
    if (v.version_hash && *v.version_hash != *vhash)
        return err(ErrorCode::integrity_failure, "imported version " + v.id + " does not match its version_hash");
    v.version_hash = *vhash;

    std::optional<Branch> add_branch;
    if (!branch_index_.count(v.branch_id)) {
        if (!new_branch || new_branch->id != v.branch_id || new_branch->head_version_id != v.id)
            return err(ErrorCode::integrity_failure, "imported version references unknown branch " + v.branch_id);
        add_branch = *new_branch;
        CV_RETURN_IF_ERROR(check_branch_name(add_branch->name));
        if (add_branch->base_version_id && !index_.count(*add_branch->base_version_id))
            return err(ErrorCode::integrity_failure, "imported branch base version is missing");
    }

    auto ni = insert_node(v);
    if (add_branch) {
        branch_index_[add_branch->id] = branches_.size();
        branch_names_[add_branch->name] = branches_.size();
        branches_.push_back(*add_branch);
    } else {
        fast_forward(branches_[branch_index_.at(v.branch_id)], ni);
    }
    return true;
}

Result<bool> VersionTree::import_branch(const Branch& in) {
    auto id = normalize_id(in.id);
    auto head = normalize_id(in.head_version_id);
    if (!id || !head) return err(ErrorCode::integrity_failure, "imported branch has an invalid id");
    auto hi = index_.find(*head);
    if (hi == index_.end()) return err(ErrorCode::integrity_failure, "imported branch head version is missing");
    if (in.base_version_id && !index_.count(*in.base_version_id))
        return err(ErrorCode::integrity_failure, "imported branch base version is missing");
    if (auto it = branch_index_.find(*id); it != branch_index_.end()) {
        Branch& cur = branches_[it->second];
        if (is_archived(cur.id) || cur.head_version_id == *head) return false;
        auto before = cur.head_version_id;
        fast_forward(cur, hi->second);
        return cur.head_version_id != before;
    }
    CV_RETURN_IF_ERROR(check_branch_name(in.name));
    Branch b = in;
    b.id = *id;
    b.head_version_id = *head;
    branch_index_[b.id] = branches_.size();
    branch_names_[b.name] = branches_.size();
    branches_.push_back(std::move(b));
    return true;
}

// ---- graph queries --------------------------------------------------------

// True if `anc` is `desc` or reachable from it through parent links. Parents
// have strictly smaller lamport, so nodes at or below anc's lamport are pruned.
bool VersionTree::reaches(std::uint32_t anc, std::uint32_t desc) const {
    if (anc == desc) return true;
    const std::uint64_t floor = nodes_[anc].version.lamport;
    if (nodes_[desc].version.lamport <= floor) return false;
    std::vector<std::uint32_t> stack{desc};
    std::unordered_set<std::uint32_t> seen{desc};
    while (!stack.empty()) {
        auto n = stack.back();
        stack.pop_back();
        for (std::uint8_t k = 0; k < nodes_[n].parent_count; ++k) {
            auto p = nodes_[n].parent[k];
            if (p == anc) return true;
            if (nodes_[p].version.lamport > floor && seen.insert(p).second) stack.push_back(p);
        }
    }
    return false;
}

Result<std::vector<std::string>> VersionTree::children(std::string_view id) const {
    auto i = idx(id);
    CV_RETURN_IF_ERROR(i);
    std::vector<std::string> out;
    for (auto c : nodes_[*i].children) out.push_back(nodes_[c].version.id);
    return out;
}

Status VersionTree::for_each_ancestor(std::string_view id, const std::function<bool(const Version&)>& fn) const {
    auto i = idx(id);
    CV_RETURN_IF_ERROR(i);
    std::deque<std::uint32_t> q{*i};
    std::unordered_set<std::uint32_t> seen{*i};
    while (!q.empty()) {
        auto n = q.front();
        q.pop_front();
        for (std::uint8_t k = 0; k < nodes_[n].parent_count; ++k) {
            auto p = nodes_[n].parent[k];
            if (!seen.insert(p).second) continue;
            if (!fn(nodes_[p].version)) return {};
            q.push_back(p);
        }
    }
    return {};
}

Result<std::vector<std::string>> VersionTree::ancestors(std::string_view id) const {
    std::vector<const Version*> found;
    CV_RETURN_IF_ERROR(for_each_ancestor(id, [&](const Version& v) { found.push_back(&v); return true; }));
    std::sort(found.begin(), found.end(), [](const Version* a, const Version* b) {
        return a->lamport != b->lamport ? a->lamport > b->lamport : a->id < b->id;
    });
    std::vector<std::string> out;
    out.reserve(found.size());
    for (auto* v : found) out.push_back(v->id);
    return out;
}

Result<bool> VersionTree::is_ancestor(std::string_view ancestor, std::string_view descendant) const {
    auto a = idx(ancestor);
    CV_RETURN_IF_ERROR(a);
    auto d = idx(descendant);
    CV_RETURN_IF_ERROR(d);
    return reaches(*a, *d);
}

Result<std::string> VersionTree::lowest_common_ancestor(std::string_view a, std::string_view b) const {
    auto ia = idx(a);
    CV_RETURN_IF_ERROR(ia);
    auto ib = idx(b);
    CV_RETURN_IF_ERROR(ib);
    if (*ia == *ib) return nodes_[*ia].version.id;

    // Paint down from both sides in descending lamport order (as git's merge-base).
    constexpr std::uint8_t kA = 1, kB = 2, kStale = 4;
    struct Entry {
        std::uint64_t lamport;
        std::uint32_t node;
        bool stale;
        bool operator<(const Entry& o) const { return lamport != o.lamport ? lamport < o.lamport : node < o.node; }
    };
    std::unordered_map<std::uint32_t, std::uint8_t> flags;
    std::priority_queue<Entry> pq;
    flags[*ia] |= kA;
    flags[*ib] |= kB;
    pq.push({nodes_[*ia].version.lamport, *ia, false});
    pq.push({nodes_[*ib].version.lamport, *ib, false});
    std::size_t nonstale = 2;
    std::vector<std::uint32_t> results;
    while (!pq.empty() && nonstale > 0) {
        Entry e = pq.top();
        pq.pop();
        if (!e.stale) --nonstale;
        std::uint8_t f = flags[e.node];
        if ((f & (kA | kB)) == (kA | kB) && !(f & kStale)) {
            results.push_back(e.node);
            f |= kStale;
            flags[e.node] = f;
        }
        for (std::uint8_t k = 0; k < nodes_[e.node].parent_count; ++k) {
            auto p = nodes_[e.node].parent[k];
            std::uint8_t pf = flags[p];
            std::uint8_t nf = pf | f;
            if (nf != pf) {
                flags[p] = nf;
                bool st = (nf & kStale) != 0;
                pq.push({nodes_[p].version.lamport, p, st});
                if (!st) ++nonstale;
            }
        }
    }
    // Drop candidates that are ancestors of other candidates.
    std::vector<std::uint32_t> best;
    for (auto r : results) {
        bool dominated = false;
        for (auto o : results)
            if (o != r && reaches(r, o)) { dominated = true; break; }
        if (!dominated) best.push_back(r);
    }
    if (best.empty()) return err(ErrorCode::internal, "no common ancestor (graph has multiple roots?)");
    auto pick = std::max_element(best.begin(), best.end(), [&](std::uint32_t x, std::uint32_t y) {
        const auto &vx = nodes_[x].version, &vy = nodes_[y].version;
        return vx.lamport != vy.lamport ? vx.lamport < vy.lamport : vx.id > vy.id;
    });
    return nodes_[*pick].version.id;
}


std::size_t VersionTree::distance_up(std::uint32_t from, std::uint32_t anc) const {
    if (from == anc) return 0;
    const std::uint64_t floor = nodes_[anc].version.lamport;
    std::vector<std::uint32_t> level{from};
    std::unordered_set<std::uint32_t> seen{from};
    std::size_t d = 0;
    while (!level.empty()) {
        ++d;
        std::vector<std::uint32_t> next;
        for (auto n : level)
            for (std::uint8_t k = 0; k < nodes_[n].parent_count; ++k) {
                auto p = nodes_[n].parent[k];
                if (p == anc) return d;
                if (nodes_[p].version.lamport > floor && seen.insert(p).second) next.push_back(p);
            }
        level = std::move(next);
    }
    return 0;
}

Result<std::vector<std::string>> VersionTree::path_between(std::string_view a, std::string_view b) const {
    auto lca = lowest_common_ancestor(a, b);
    CV_RETURN_IF_ERROR(lca);
    auto ia = *idx(a), ib = *idx(b), il = *idx(*lca);

    auto up = [&](std::uint32_t from) {
        std::vector<std::uint32_t> path;
        if (from == il) return std::vector<std::uint32_t>{il};
        const std::uint64_t floor = nodes_[il].version.lamport;
        std::unordered_map<std::uint32_t, std::uint32_t> prev{{from, from}};
        std::deque<std::uint32_t> q{from};
        while (!q.empty() && !prev.count(il)) {
            auto n = q.front();
            q.pop_front();
            for (std::uint8_t k = 0; k < nodes_[n].parent_count; ++k) {
                auto p = nodes_[n].parent[k];
                if (p != il && nodes_[p].version.lamport <= floor) continue;
                if (prev.emplace(p, n).second) q.push_back(p);
            }
        }
        for (auto n = il; ; n = prev.at(n)) {
            path.push_back(n);
            if (n == from) break;
        }
        std::reverse(path.begin(), path.end());  // from ... il
        return path;
    };
    auto pa = up(ia);
    auto pb = up(ib);
    std::vector<std::string> out;
    for (auto n : pa) out.push_back(nodes_[n].version.id);
    for (auto it = pb.rbegin() + 1; it != pb.rend(); ++it) out.push_back(nodes_[*it].version.id);
    return out;
}

Result<std::vector<std::string>> VersionTree::branches_containing(std::string_view version_id) const {
    auto vi = idx(version_id);
    CV_RETURN_IF_ERROR(vi);
    std::vector<std::string> out;
    for (const auto& b : branches_)
        if (!is_archived(b.id) && reaches(*vi, index_.at(b.head_version_id))) out.push_back(b.id);
    return out;
}

Result<VersionRelation> VersionTree::relate(std::string_view from, std::string_view to) const {
    auto lca = lowest_common_ancestor(from, to);
    CV_RETURN_IF_ERROR(lca);
    auto fi = *idx(from), ti = *idx(to), li = *idx(*lca);
    VersionRelation r;
    r.from_version_id = nodes_[fi].version.id;
    r.to_version_id = nodes_[ti].version.id;
    r.common_ancestor_id = *lca;
    r.distance_from = distance_up(fi, li);
    r.distance_to = distance_up(ti, li);
    r.distance = r.distance_from + r.distance_to;
    r.from_is_ancestor_of_to = (fi == li);
    r.to_is_ancestor_of_from = (ti == li);
    r.from_branch_ids = *branches_containing(from);
    r.to_branch_ids = *branches_containing(to);
    return r;
}

// ---- integrity ------------------------------------------------------------

Status VersionTree::validate() const {
    if (nodes_.empty()) return err(ErrorCode::integrity_failure, "tree has no versions");
    if (index_.size() != nodes_.size()) return err(ErrorCode::integrity_failure, "version index out of sync");
    std::size_t roots = 0;
    for (std::size_t i = 0; i < nodes_.size(); ++i) {
        const Node& n = nodes_[i];
        const Version& v = n.version;
        if (!Uuid::is_valid(v.id)) return err(ErrorCode::integrity_failure, "invalid version id: " + v.id);
        auto it = index_.find(v.id);
        if (it == index_.end() || it->second != i) return err(ErrorCode::integrity_failure, "version index mismatch: " + v.id);
        if (v.parent_ids.size() > 2 || v.parent_ids.size() != n.parent_count)
            return err(ErrorCode::integrity_failure, "bad parent count on " + v.id);
        if (v.parent_ids.empty()) {
            ++roots;
            if (i != 0) return err(ErrorCode::integrity_failure, "root must be the first version");
        }
        std::uint64_t max_l = 0;
        for (std::size_t k = 0; k < v.parent_ids.size(); ++k) {
            auto pit = index_.find(v.parent_ids[k]);
            if (pit == index_.end()) return err(ErrorCode::integrity_failure, "missing parent of " + v.id);
            if (pit->second != n.parent[k]) return err(ErrorCode::integrity_failure, "parent index mismatch on " + v.id);
            if (pit->second >= i) return err(ErrorCode::cycle_detected, "cycle or misordered parent at " + v.id);
            if (k == 1 && v.parent_ids[0] == v.parent_ids[1]) return err(ErrorCode::integrity_failure, "duplicate parent on " + v.id);
            max_l = std::max(max_l, nodes_[pit->second].version.lamport);
        }
        if (!v.parent_ids.empty() && v.lamport <= max_l)
            return err(ErrorCode::integrity_failure, "lamport not increasing at " + v.id);
        if (!branch_index_.count(v.branch_id)) return err(ErrorCode::integrity_failure, "version references unknown branch: " + v.id);
    }
    if (roots != 1) return err(ErrorCode::integrity_failure, "tree must have exactly one root");

    std::unordered_set<std::string> names;
    for (std::size_t i = 0; i < branches_.size(); ++i) {
        const Branch& b = branches_[i];
        auto bi = branch_index_.find(b.id);
        if (bi == branch_index_.end() || bi->second != i) return err(ErrorCode::integrity_failure, "branch index mismatch: " + b.id);
        if (!Uuid::is_valid(b.id)) return err(ErrorCode::integrity_failure, "invalid branch id");
        if (!check_name_shape(b.name).ok()) return err(ErrorCode::integrity_failure, "invalid branch name");
        if (!index_.count(b.head_version_id)) return err(ErrorCode::integrity_failure, "branch head missing: " + b.name);
        if (b.base_version_id && !index_.count(*b.base_version_id)) return err(ErrorCode::integrity_failure, "branch base missing: " + b.name);
        if (!is_archived(b.id) && !names.insert(b.name).second)
            return err(ErrorCode::already_exists, "duplicate branch name: " + b.name);
    }
    if (names.size() != branch_names_.size()) return err(ErrorCode::integrity_failure, "branch name index out of sync");
    for (const auto& a : archived_)
        if (!branch_index_.count(a)) return err(ErrorCode::integrity_failure, "archived branch unknown: " + a);
    if (!index_.count(head_id_)) return err(ErrorCode::integrity_failure, "head version missing");
    auto cb = branch_index_.find(current_branch_id_);
    if (cb == branch_index_.end() || is_archived(current_branch_id_))
        return err(ErrorCode::integrity_failure, "current branch missing or archived");
    return verify_chain();
}

Result<std::string> VersionTree::expected_version_hash(const Version& v) const {
    std::vector<std::string> parent_hashes;
    for (const auto& p : v.parent_ids) {
        const Version* pv = find_version(p);
        if (!pv) return err(ErrorCode::integrity_failure, "missing parent " + p + " of " + v.id);
        if (!pv->version_hash) return err(ErrorCode::integrity_failure, "parent " + p + " has no version_hash");
        parent_hashes.push_back(*pv->version_hash);
    }
    return compute_version_hash(v, std::move(parent_hashes));
}

Status VersionTree::verify_chain() const {
    // nodes_ is topological, so each parent is verified before its children.
    for (const auto& n : nodes_) {
        const Version& v = n.version;
        if (!v.version_hash) return err(ErrorCode::integrity_failure, "version " + v.id + " has no version_hash");
        std::vector<std::string> parent_hashes;
        for (std::uint8_t k = 0; k < n.parent_count; ++k) parent_hashes.push_back(*nodes_[n.parent[k]].version.version_hash);
        if (compute_version_hash(v, std::move(parent_hashes)) != *v.version_hash)
            return err(ErrorCode::integrity_failure, "hash chain broken at version " + v.id);
    }
    return {};
}

// ---- serialization --------------------------------------------------------

Json VersionTree::to_json() const {
    Json versions = Json::array();
    for (const auto& n : nodes_) versions.push_back(::chronovault::to_json(n.version));
    Json branches = Json::array();
    for (const auto& b : branches_) branches.push_back(::chronovault::to_json(b));
    std::vector<std::string> arch(archived_.begin(), archived_.end());
    std::sort(arch.begin(), arch.end());
    return Json{{"format_version", 2},
                {"versions", std::move(versions)},
                {"branches", std::move(branches)},
                {"archived_branch_ids", arch},
                {"head_version_id", head_id_},
                {"current_branch_id", current_branch_id_}};
}

Json VersionTree::branches_json() const {
    Json branches = Json::array();
    for (const auto& b : branches_) branches.push_back(::chronovault::to_json(b));
    std::vector<std::string> arch(archived_.begin(), archived_.end());
    std::sort(arch.begin(), arch.end());
    return Json{{"branches", std::move(branches)}, {"archived_branch_ids", arch}};
}

Result<VersionTree> VersionTree::from_json(const Json& j) {
    auto bad = [](std::string m) { return err(ErrorCode::serialization_error, std::move(m)); };
    if (!j.is_object()) return bad("version tree must be an object");
    // 1 = before CV-14 (no hashes; upgraded on load), 2 = every version hashed.
    if (!j.contains("format_version") || !j["format_version"].is_number_integer() ||
        (j["format_version"].get<int>() != 1 && j["format_version"].get<int>() != 2))
        return err(ErrorCode::unsupported, "unsupported version tree format");
    const bool legacy = j["format_version"].get<int>() == 1;
    for (const char* k : {"versions", "branches"})
        if (!j.contains(k) || !j[k].is_array()) return bad(std::string("missing array: ") + k);
    for (const char* k : {"head_version_id", "current_branch_id"})
        if (!j.contains(k) || !j[k].is_string()) return bad(std::string("missing string: ") + k);

    std::vector<Version> raw;
    std::unordered_map<std::string, std::size_t> raw_index;
    for (const auto& vj : j["versions"]) {
        auto v = version_from_json(vj);
        CV_RETURN_IF_ERROR(v);
        if (!raw_index.emplace(v->id, raw.size()).second) return err(ErrorCode::already_exists, "duplicate version id " + v->id);
        raw.push_back(std::move(*v));
    }
    if (raw.empty()) return err(ErrorCode::integrity_failure, "tree has no versions");

    // Topological order (Kahn); detects missing parents, cycles and roots.
    std::vector<std::vector<std::size_t>> kids(raw.size());
    std::vector<std::size_t> pending(raw.size(), 0);
    std::vector<std::size_t> roots;
    for (std::size_t i = 0; i < raw.size(); ++i) {
        const auto& ps = raw[i].parent_ids;
        if (ps.size() == 2 && ps[0] == ps[1]) return err(ErrorCode::integrity_failure, "duplicate parent on " + raw[i].id);
        if (ps.empty()) roots.push_back(i);
        for (const auto& p : ps) {
            if (p == raw[i].id) return err(ErrorCode::cycle_detected, "version is its own parent: " + p);
            auto it = raw_index.find(p);
            if (it == raw_index.end()) return err(ErrorCode::integrity_failure, "missing parent " + p + " of " + raw[i].id);
            kids[it->second].push_back(i);
            ++pending[i];
        }
    }
    if (roots.size() != 1) return err(ErrorCode::integrity_failure, "tree must have exactly one root");
    std::vector<std::size_t> order;
    std::deque<std::size_t> q(roots.begin(), roots.end());
    while (!q.empty()) {
        auto i = q.front();
        q.pop_front();
        order.push_back(i);
        for (auto c : kids[i])
            if (--pending[c] == 0) q.push_back(c);
    }
    if (order.size() != raw.size()) return err(ErrorCode::cycle_detected, "version graph contains a cycle");

    VersionTree t;
    for (auto i : order) {
        Version& v = raw[i];
        // Parents were inserted (and hash-checked) before their children.
        auto expected = t.expected_version_hash(v);
        CV_RETURN_IF_ERROR(expected);
        if (!v.version_hash) {
            if (!legacy) return err(ErrorCode::integrity_failure, "version " + v.id + " has no version_hash");
            v.version_hash = *expected;  // one-time upgrade of a pre-CV-14 tree
        } else if (*v.version_hash != *expected) {
            return err(ErrorCode::integrity_failure, "hash chain broken at version " + v.id);
        }
        t.insert_node(v);
    }

    for (const auto& bj : j["branches"]) {
        auto b = branch_from_json(bj);
        CV_RETURN_IF_ERROR(b);
        if (t.branch_index_.count(b->id)) return err(ErrorCode::already_exists, "duplicate branch id " + b->id);
        t.branch_index_[b->id] = t.branches_.size();
        t.branches_.push_back(std::move(*b));
    }
    if (j.contains("archived_branch_ids")) {
        if (!j["archived_branch_ids"].is_array()) return bad("archived_branch_ids must be an array");
        for (const auto& a : j["archived_branch_ids"]) {
            if (!a.is_string()) return bad("archived_branch_ids must contain strings");
            t.archived_.insert(a.get<std::string>());
        }
    }
    for (std::size_t i = 0; i < t.branches_.size(); ++i) {
        const auto& b = t.branches_[i];
        if (t.is_archived(b.id)) continue;
        if (!t.branch_names_.emplace(b.name, i).second) return err(ErrorCode::already_exists, "duplicate branch name " + b.name);
    }
    t.head_id_ = j["head_version_id"].get<std::string>();
    t.current_branch_id_ = j["current_branch_id"].get<std::string>();
    CV_RETURN_IF_ERROR(t.validate());
    return t;
}

Json version_comparison_to_json(const VersionRelation& r, const std::vector<FileChange>& files) {
    Json arr = Json::array();
    for (const auto& f : files) arr.push_back(to_json(f));
    return Json{{"from_version_id", r.from_version_id},
                {"to_version_id", r.to_version_id},
                {"common_ancestor_id", r.common_ancestor_id.empty() ? Json(nullptr) : Json(r.common_ancestor_id)},
                {"files", std::move(arr)},
                {"distance", r.distance},
                {"from_branch_ids", r.from_branch_ids},
                {"to_branch_ids", r.to_branch_ids}};
}

}  // namespace chronovault::graph
