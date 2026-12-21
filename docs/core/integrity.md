# Tamper-evident history (CV-14)

Header: `chronovault/integrity.h` (in `cv_foundation`). Used by `graph::VersionTree`,
`Workspace`, `cv_verify`, `cv verify` and the Supabase `version_hash` columns.

## What is hashed

```
operation_hash = sha256(canonical_operation_bytes(op))      every Operation field except version_hash
version_hash   = sha256(canonical_version_bytes(v, parents)) id, lamport, operation_id, operation_hash,
                                                             sorted parent version_hashes
```

A version's hash commits to its whole ancestry. Changing a byte of any recorded operation (path,
content hash, timestamp, ...), or any parent link or lamport, changes that version's hash and the
hash of every descendant.

Not hashed, on purpose:

| Field | Why |
|---|---|
| `Version.label` | Display text only. It can be reworded (`undo:`/`redo:` labels). |
| `Version.branch_id` | A conflict import puts versions on a branch id chosen by the importing device. |
| `Version.created_at` | Already covered through `op.created_at`. The root has no operation, and leaving its time out lets every device derive the **same root hash** from the workspace id. |
| `Version.manifest_id` | Versions are operation-based. Snapshot manifests have their own `manifest_hash`. |
| `Operation.version_hash` | It is derived from the operation hash. |

### Canonical encoding (frozen)

A header line (`cvop1` / `cvversion1`) followed by one line per field: `<name> <byte length> <value>\n`.
An absent optional value is written as `<name> -\n`. Integers are decimal. The length prefix makes the
encoding unambiguous for any bytes in the values (tested). Parent hashes are sorted. Golden vectors in
`core/tests/test_foundation_integrity.cpp` were cross-checked with Python's `hashlib`, so a server-side
recomputation (Postgres `sha256()`) can reproduce them. Any change needs a new header
(`cvop2`, ...), never an edit to this one.

## Where it is enforced

| Point | Check | On failure |
|---|---|---|
| `VersionTree::add_version` | Computes the hash. If `NewVersion::expected_version_hash` is set (a remote claim), it must match **before** anything changes. | `integrity_failure`, tree unchanged |
| `VersionTree::import_version` | Recomputes and compares a claimed `version_hash`. | `integrity_failure`, nothing inserted |
| `VersionTree::from_json` (load) | Recomputes every hash in topological order. Format 2 requires a hash on every version. Format 1 (pre-CV-14) is upgraded once. | `integrity_failure` |
| `VersionTree::validate` | Structural invariants + `verify_chain()`. | `integrity_failure` |
| `Workspace::open` | The checks above plus operation links: `operation_hash(op) == version.operation_hash`, ids/lamport/parent match, every op has a version. | Open fails with `integrity_failure` |
| `Workspace` conflict import | Hashes the whole divergent chain before creating the branch. | `integrity_failure`, history unchanged |
| `cv_verify` / `cv verify` | Everything above, on demand. | `integrity_failure` (CLI exit 6) |

Local operations get their `version_hash` when they are recorded. The queued (pushed) operation
carries it as the claim that other devices and the server verify.

## Root and null parents

The root version is client-only. Its id, its main-branch id and its hash are derived from
`workspace_id` (see `docs/core/workspace.md`). Following the contract, an operation applied at the
root has `parent_version_id: null`, because the server has no root row and its parent check would
otherwise reject the first push of every device. Clients map a null parent to the derived root, so
the hash chain is the same everywhere.

## Threat model (honest scope)

- **Detected:** accidental corruption (bit rot, bad sync, buggy migrations), edits to any recorded
  operation or link, and forged or altered operations received through sync, including in transit
  and from the server.
- **Not prevented on its own:** an attacker with write access to the local state dir who rewrites
  the history and recomputes every descendant hash consistently. There is no secret key; this is
  the Git model. The defence is an **anchor**: compare the head `version_hash` with another device or
  with the server's write-once `version_hash` column. Server-side recomputation and signed heads
  are follow-ups.

## Supabase

Migration `20261221000008_version_hash.sql` adds `version_hash` to `operations` and `versions`.
`push_operations` stores the claim and `pull_operations` returns it. A trigger makes the column
**write-once for everyone, including the service role**. The service role may still backfill a row
that has no hash (pushed by a pre-CV-14 client). Test: `supabase/tests/08_version_hash.sql`.

## Verify

```
ctest --test-dir build -R "integrity|graph_version_tree|workspace|cli_e2e"
CV_START_TEMP_CLUSTER=1 bash supabase/tests/run_local.sh
```
