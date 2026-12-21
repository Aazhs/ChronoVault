#pragma once
// Version graph (CV-03): immutable versions in a DAG plus branch records.
//
// Thread safety: NOT internally synchronized. The engine serializes all access
// (one writer, or external reader/writer locking). const methods are safe to
// call concurrently with each other as long as no mutator runs.
//
// Invariants (enforced on every mutation, re-checked by validate()):
//  - exactly one root (no parents); every other version has 1 or 2 existing,
//    distinct parents (2 only for merges);
//  - lamport is strictly greater than each parent's lamport (so the graph is
//    acyclic by construction; validate() additionally runs a topological check);
//  - version ids are unique; every version's branch exists (possibly archived);
//  - active branch names are unique and 1..128 bytes; heads and bases exist;
//  - versions are immutable: there is no API to modify or remove one;
//  - branches are never silently dropped: delete_branch only *archives* a
//    branch whose head stays reachable from another active branch;
//  - CV-14: every version carries version_hash, computed on insert from its
//    operation_hash and its parents' hashes; imports and loads recompute it.
//
// Branch-on-commit: add_version() on a branch whose head is not the version's
// parent (user checked out an older version, then changed something) never
// overwrites the branch. A new branch "branch-<first 8 chars of version id>"
// (origin user, base = parent) is created, the version goes on it, and it
// becomes the current branch. The result reports `created_branch`.

#include "chronovault/error.h"
#include "chronovault/graph/diff.h"
#include "chronovault/model.h"
#include "chronovault/model_json.h"

#include <cstdint>
#include <functional>
#include <optional>
#include <string>
#include <string_view>
#include <unordered_map>
#include <unordered_set>
#include <vector>

namespace chronovault::graph {

struct RootOptions {
    std::string label = "Initial version";
    std::optional<std::string> manifest_id;
    std::string branch_name = "main";
    std::string version_id;  // empty => generated
    std::string branch_id;   // empty => generated
    std::string created_at;  // empty => now
};

struct NewVersion {
    std::vector<std::string> parent_ids;  // empty => [current head]; 1, or 2 for a merge
    std::string branch_id;                // empty => current branch
    std::optional<std::string> operation_id;
    std::optional<std::string> manifest_id;
    std::string label;
    std::uint64_t lamport = 0;            // 0 => max(parent lamport) + 1
    std::string version_id;               // empty => generated (explicit ids are for sync/tests)
    std::string created_at;               // empty => now
    /// CV-14: hash of the operation record (chronovault/integrity.h). Bound
    /// into version_hash; empty only for versions without an operation.
    std::optional<std::string> operation_hash;
    /// CV-14: if set, add_version fails with integrity_failure (changing
    /// nothing) unless the computed version_hash equals it.
    std::optional<std::string> expected_version_hash;
};

struct AddVersionResult {
    Version version;
    std::optional<Branch> created_branch;  // set when divergent history forced a new branch
};

/// Relationship metadata between two versions.
struct VersionRelation {
    std::string from_version_id;
    std::string to_version_id;
    std::string common_ancestor_id;  // merge base (highest lamport if several)
    std::size_t distance_from = 0;   // parent steps from -> common ancestor
    std::size_t distance_to = 0;     // parent steps to -> common ancestor
    std::size_t distance = 0;        // distance_from + distance_to
    bool from_is_ancestor_of_to = false;
    bool to_is_ancestor_of_from = false;
    std::vector<std::string> from_branch_ids;  // active branches whose history contains `from`
    std::vector<std::string> to_branch_ids;
};

class VersionTree {
public:
    /// Creates a tree with a root version (lamport 0) and the main branch; head = root.
    static Result<VersionTree> create_root(const RootOptions& options = {});

    // ---- mutation -------------------------------------------------------
    Result<AddVersionResult> add_version(const NewVersion& request);
    /// Creates a branch at `from_version_id` (empty => head). Does not move head.
    /// origin must be user or conflict.
    Result<Branch> create_branch(std::string_view name, std::string_view from_version_id = {},
                                 BranchOrigin origin = BranchOrigin::user);
    Status delete_branch(std::string_view branch_id);

    /// Pure metadata: moves head (no file restoration). The current branch changes
    /// only if the version is the head of an active branch (current one preferred).
    Result<Version> checkout_version(std::string_view version_id);
    /// Selects a branch by id or name; head = its head.
    Result<Branch> checkout_branch(std::string_view id_or_name);

    /// Inserts an externally supplied version (sync). Parents must exist
    /// (integrity_failure otherwise); an identical existing version is a no-op
    /// (returns false). If its branch is unknown, `new_branch` must describe it
    /// (head == version id). An existing branch fast-forwards when its head is
    /// an ancestor of the version. Never moves the checked-out head.
    Result<bool> import_version(const Version& version, const std::optional<Branch>& new_branch = std::nullopt);
    /// Inserts/fast-forwards an externally supplied branch whose head exists.
    Result<bool> import_branch(const Branch& branch);

    // ---- lookup (O(1) average) -----------------------------------------
    std::size_t version_count() const noexcept { return nodes_.size(); }
    bool has_version(std::string_view id) const { return index_.count(std::string(id)) != 0; }
    const Version* find_version(std::string_view id) const;
    Result<Version> get_version(std::string_view id) const;
    const Branch* find_branch(std::string_view id) const;  // includes archived
    const Branch* find_branch_by_name(std::string_view name) const;  // active only
    Result<Branch> get_branch(std::string_view id_or_name) const;
    bool is_archived(std::string_view branch_id) const { return archived_.count(std::string(branch_id)) != 0; }
    std::vector<Branch> list_branches() const;  // active, creation order

    const std::string& root_id() const noexcept { return nodes_.front().version.id; }
    const std::string& head_version_id() const noexcept { return head_id_; }
    const std::string& current_branch_id() const noexcept { return current_branch_id_; }
    const Version& head_version() const { return nodes_[index_.at(head_id_)].version; }
    const Branch& current_branch() const { return branches_[branch_index_.at(current_branch_id_)]; }
    /// True when head is not the current branch's head (older version checked out).
    bool is_detached() const { return current_branch().head_version_id != head_id_; }

    // ---- graph queries --------------------------------------------------
    Result<std::vector<std::string>> children(std::string_view id) const;  // insertion order
    /// Strict ancestors, ordered by lamport descending then id.
    Result<std::vector<std::string>> ancestors(std::string_view id) const;
    /// Breadth-first from `id` (excluded); fn returns false to stop early.
    Status for_each_ancestor(std::string_view id, const std::function<bool(const Version&)>& fn) const;
    /// Reflexive: a version is its own ancestor.
    Result<bool> is_ancestor(std::string_view ancestor, std::string_view descendant) const;
    Result<std::string> lowest_common_ancestor(std::string_view a, std::string_view b) const;
    /// Shortest path a ... lca ... b following parent links up then child links down.
    Result<std::vector<std::string>> path_between(std::string_view a, std::string_view b) const;
    Result<VersionRelation> relate(std::string_view from, std::string_view to) const;
    /// Active branches whose history (head and its ancestors) contains the version.
    Result<std::vector<std::string>> branches_containing(std::string_view version_id) const;

    // ---- integrity & persistence ---------------------------------------
    /// Structural invariants plus verify_chain().
    Status validate() const;
    /// CV-14: recomputes every version_hash from its operation_hash and its
    /// parents' hashes (topological order); integrity_failure on the first
    /// mismatch or missing hash.
    Status verify_chain() const;
    /// The version_hash a version with these fields would get under `parent_ids`
    /// (which must exist). Used to check a remote claim before inserting.
    Result<std::string> expected_version_hash(const Version& v) const;
    Json to_json() const;
    /// Branch part of to_json() only: {"branches":[all, incl. archived],
    /// "archived_branch_ids":[...]}. O(branches); used by incremental journals.
    Json branches_json() const;
    static Result<VersionTree> from_json(const Json& j);

private:
    struct Node {
        Version version;
        std::uint32_t parent[2] = {0, 0};
        std::uint8_t parent_count = 0;
        std::vector<std::uint32_t> children;
    };

    VersionTree() = default;
    Status check_branch_name(std::string_view name, std::string_view ignore_id = {}) const;
    Result<std::uint32_t> idx(std::string_view id) const;
    std::uint32_t insert_node(const Version& v);  // parents already validated
    bool reaches(std::uint32_t anc, std::uint32_t desc) const;
    std::size_t distance_up(std::uint32_t from, std::uint32_t anc) const;
    void fast_forward(Branch& b, std::uint32_t version_idx);
    Status validate_new_version(const Version& v) const;

    std::vector<Node> nodes_;                                      // topological (parents first)
    std::unordered_map<std::string, std::uint32_t> index_;         // id -> node
    std::vector<Branch> branches_;                                 // all, incl. archived
    std::unordered_map<std::string, std::size_t> branch_index_;    // id -> branches_
    std::unordered_map<std::string, std::size_t> branch_names_;    // active name -> branches_
    std::unordered_set<std::string> archived_;
    std::string head_id_;
    std::string current_branch_id_;
};

/// VersionComparison JSON per schema (extra informational fields: distance,
/// from_branch_ids, to_branch_ids). `files` come from compare_file_maps().
Json version_comparison_to_json(const VersionRelation& relation, const std::vector<FileChange>& files);

}  // namespace chronovault::graph
