# Version graph (CV-03)

Target `cv_graph` (links `cv_foundation`). Headers: `chronovault/graph/version_tree.h`, `chronovault/graph/diff.h`.

## VersionTree
A DAG of immutable `Version` records (0..2 parents; 2 only for merges) plus `Branch` records, with
hash-indexed lookup (`unordered_map` by id; O(1) average), a children index and per-node parent indices.

**Thread safety:** not internally synchronized; the engine serializes access (const methods may run concurrently with each other).

### Invariants (every insert, and `validate()`)
- One root; parents exist and are distinct; `lamport` strictly greater than each parent's (so acyclic; `validate()` and `from_json` also run a topological check -> `cycle_detected`).
- Duplicate ids -> `already_exists`; self-parent -> `cycle_detected`; unknown parent -> `not_found` (`add_version`) or `integrity_failure` (`import_version`, `from_json`).
- Branch names unique among active branches, 1..128 bytes, no control chars; heads/bases/version branches must exist.
- No mutation API for versions. `delete_branch` only **archives** a branch whose head is reachable from another active branch (else `invalid_state`); the current branch cannot be deleted. Archived branches and all versions stay in the data and in JSON.

### Commit and auto-branching
`add_version` defaults: parents = `[head]`, branch = current branch, lamport = max(parent)+1. If the target branch's head is **not** the version's first parent (user checked out an older version and changed something), the branch is left untouched and a new branch `branch-<first 8 chars of version id>` (origin `user`, base = parent) takes the version and becomes current. `AddVersionResult::created_branch` reports it. Otherwise the branch head advances. Head and current branch always move to the new version.

### Checkout (metadata only)
`checkout_version(id)` moves head (current branch switches only if the version is some branch's head); `checkout_branch(id|name)`. `is_detached()` is true when head != current branch head. Restoring files is the caller's job (snapshot layer).

### Queries
`children`, `ancestors` (lamport desc), `for_each_ancestor` (BFS, early stop), `is_ancestor` (reflexive), `lowest_common_ancestor` (git-style paint-down by lamport priority queue; criss-cross merges pick the highest-lamport non-dominated base), `path_between` (up to LCA, down to target), `branches_containing`, `relate` -> `VersionRelation` (common ancestor, distances, branches containing each side). 100k-version linear chain: LCA/is_ancestor in tens of ms.

### Sync import
`import_version(v, optional new_branch)` verifies parents (missing -> `integrity_failure`), lamport, branch; identical re-import is a no-op (`false`); same id with different content is `integrity_failure`. Existing branches fast-forward only if their head is an ancestor; the checked-out head never moves. `import_branch` does the same for branch records.

### Persistence
`to_json()` / `VersionTree::from_json()`: `{format_version:1, versions[], branches[], archived_branch_ids[], head_version_id, current_branch_id}` using the schema `Version`/`Branch` shapes. Load validates everything (shape -> `serialization_error`, unsupported format -> `unsupported`, graph problems as above). Version order in the file does not matter.

## Diff (`diff.h`)
- `diff_lines(old, new, context=3)`: Myers O(ND) line diff -> `DiffHunk`s (`old_start/old_lines/new_start/new_lines/lines` with `' '`, `'-'`, `'+'` prefixes, 1-based starts; zero-length sides use the unified-diff "line before" start). Deletes precede inserts in a change block; hunks closer than 2*context merge. A final line lacking `\n` is distinguished and followed by `\ No newline at end of file`. Edit distance > 3000 (after trimming common prefix/suffix) falls back to a non-minimal replace-all for bounded memory.
- `looks_binary` (NUL in first 8 KiB), `compare_file_maps(old, new)` -> sorted `FileChange` list (added/removed/modified/unchanged/renamed; renames pair a removed and an added path with equal hash, same basename first), `fill_text_diff` (sets `is_binary`/`hunks`).
- JSON: `to_json(FileChange)`, `to_json(DiffHunk)`, `version_comparison_to_json(VersionRelation, files)` (schema fields plus informational `distance`, `from_branch_ids`, `to_branch_ids`).

## Tests
`ctest --test-dir build-graph -R graph` -> `test_graph_version_tree`, `test_graph_diff`, `test_graph_perf`.
