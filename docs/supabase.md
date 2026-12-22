# Supabase schema and permissions

All SQL lives in `supabase/`. Tables mirror `contracts/operation.schema.json` (M1, v1): snake_case columns, uuid ids,
`lamport bigint`, content hashes `sha256:<64 hex>`, canonical workspace-relative POSIX paths.

## Schema overview

| Table | Key columns / constraints |
|---|---|
| `profiles` | `id` -> `auth.users` (1:1, auto-created by trigger), `display_name`, `avatar_url` |
| `workspaces` | `id`, `name`, `description`, `created_by`; creator is inserted as `owner` by trigger |
| `workspace_members` | PK `(workspace_id, user_id)`, `role` in `owner/editor/viewer`; last owner cannot leave/be demoted |
| `account_workspace_keys` | One wrapped workspace key per `(workspace_id, user_id)`, linked to the corresponding membership |
| `devices` | `id`, `user_id` (default `auth.uid()`), `name`, `platform`, `public_key` (placeholder), `last_seen_at` |
| `branches` | `id`, `workspace_id`, `name` (unique per ws), `head_version_id`, `base_version_id`, `origin` main/user/conflict (one `main` per ws) |
| `versions` | `id`, `workspace_id`, `parent_ids uuid[]` (<= 2, distinct, must exist in same ws), `branch_id`, `operation_id`, `manifest_id`, `label`, `lamport >= 0` |
| `operations` | contract `Operation` 1:1 (`kind`, `path`, `new_path`, `parent_version_id`, `version_id`, `before_hash`, `after_hash`, `restore_from_version_id`, `reverts_operation_id`, `lamport > 0`, `created_at`, `idempotency_key`) plus server `received_at`. `UNIQUE(workspace_id, idempotency_key)`; key must equal `<device_id>:<lamport>`; rename/move require `new_path`; restore requires `restore_from_version_id` |
| `snapshot_manifests` | `entries jsonb` (validated: sorted unique valid paths, hashes, chunk lists), `total_size` (must equal sum of entry sizes), `manifest_hash`; `version_id` is informational (`versions.manifest_id` is the authoritative FK) |
| `version_reviews` | AI Version Review (CV-13): `from_version_id`, `to_version_id`, `provider`, `model`, `prompt_version`, `status` pending/running/completed/failed/dismissed, `summary`, `changes jsonb[]`, `risks jsonb[]`, `recommendation`; `UNIQUE(from, to, provider, model, prompt_version)` |
| `sync_cursors` | per `(device_id, workspace_id)` `last_pulled_lamport` / `last_pushed_lamport` |

Domains: `cv_content_hash`, `cv_rel_path` (rejects empty, leading `/`, `\`, control chars, `.`/`..` segments, `//`, trailing `/`, drive prefixes).

Integrity:
- Cross-table references use composite FKs `(workspace_id, id)`, so cross-workspace links are impossible. Circular references (version <-> operation, branch head) are `DEFERRABLE INITIALLY DEFERRED`; always write operations through `push_operations` (or one transaction).
- `operations`, `versions`, `snapshot_manifests` are append-only: UPDATE/DELETE raise `restrict_violation` (23001) unless the caller is `service_role`; deletes cascading from a deleted workspace are allowed. Users have no UPDATE/DELETE grant at all (defense in depth).
- Branch head can only move to a same-workspace version with `lamport >=` the current head; branches cannot be deleted by users (history is preserved).
- Deleting a user who owns an operation's device is blocked (`ON DELETE RESTRICT`), as is removing a sole workspace owner.
- Indexes: ops by `(workspace_id, lamport, id)` and `(workspace_id, created_at)`, versions by `(workspace_id, branch_id, lamport)`, members by `user_id`, reviews by `(workspace_id, from, to)`.

## RLS model

RLS is enabled on every table; `anon` has no table privileges. Privileges are revoked first, then granted per column where useful (e.g. only `name, description` of a workspace are updatable).
`public.is_workspace_member(ws uuid, min_role text default 'viewer')` is `SECURITY DEFINER` (fixed `search_path`) and ranks viewer < editor < owner.

| Table | select | insert | update | delete |
|---|---|---|---|---|
| profiles | own | trigger only | own (`display_name`, `avatar_url`) | - |
| workspaces | members | `created_by = auth.uid()` | owner | owner |
| workspace_members | members | owner | owner (`role`) | owner, or leave (own row) |
| account_workspace_keys | own | own row, workspace owner | none | none |
| devices | own | `user_id = auth.uid()` | own | own |
| branches | members | editor+ | editor+ (`name`, `head_version_id`) | none |
| versions / snapshot_manifests | members | editor+ | none | none |
| operations | members | editor+ and `is_own_device(device_id)` | none | none |
| version_reviews | members | editor+ | creator or owner (result columns) | creator or owner |
| sync_cursors | own | own + member | own | own |

Members can read their own profiles. The `workspace_member_list` RPC returns co-member emails for a workspace, and owners can call `invite_member` to add an existing account. Realtime delivery for operations, branches and versions respects RLS.

## Account workspaces

- [Account setup](../supabase/migrations/20261222000001_account_workspace.sql) adds `account_workspace_keys` and `create_account_workspace(member, ws, wrapped_key)`. The RPC checks the caller, serializes creation for that account and refuses to create a second default when an owned workspace already exists.
- [Named projects](../supabase/migrations/20261222000002_folder_workspace.sql) adds `create_folder_workspace(member, ws, folder_name, wrapped_key)`. This explicit request allows more projects. Both RPCs insert the workspace and the owner’s wrapped key in one transaction.
- The app can read only the signed-in user’s envelope. An invitation grants membership without copying the owner’s envelope. See [unlock and recovery](cloud.md#unlock-and-recovery).

## Storage layout

Private bucket `snapshots`. Object path: `<workspace_id>/<content_hash>`, where `content_hash` is `sha256:<64 hex>` (bare 64 hex also accepted); any other shape is denied.
Policies on `storage.objects`: members read, editors insert, owners delete; no UPDATE (blobs are immutable/content-addressed). ChronoVault uploads encrypted blobs using keyed addresses. See [cloud format and limits](cloud.md#cloud-format-and-limits).

## RPC contracts (security invoker, RLS applies; `authenticated` only)

### `push_operations(ops jsonb) returns jsonb`
`ops` is an array (max 500) of contract `Operation` objects. Optional extension fields: `branch_id` (default: the workspace main branch, created on demand), `label`, `manifest_id`. Ops are processed in lamport order, each in its own savepoint; results keep input order. The version row is created with the operation and the branch head fast-forwards when the op builds on it.

```json
{"results":[
  {"index":0,"id":"0b6f2c1e-...","idempotency_key":"a1b2...:1","status":"accepted"},
  {"index":1,"id":"1c7a3d2f-...","idempotency_key":"a1b2...:2","status":"duplicate"},
  {"index":2,"id":"...","idempotency_key":"...","status":"rejected",
   "error":{"code":"integrity_failure","message":"insert or update on table ...","sqlstate":"23503"}}],
 "accepted":1,"duplicate":1,"rejected":1}
```
`status` maps to core `ISyncTransport`: `accepted`, `duplicate` (same id and key already stored), `rejected` (`error.code` uses names from `contracts/error_codes.md`: `invalid_argument`, `integrity_failure`, `already_exists` (key/id reused by another op), `invalid_state` (permission/immutability), `internal`). Raises `22023` only when `ops` is not an array or has > 500 items.

### Current sync cursor

The app calls `pull_operations_by_seq(ws, since_seq, limit)` to read rows ordered by server-assigned `server_seq`. Start at zero and continue with `next_since_seq` while `has_more` is true. This includes late uploads from offline devices with older Lamport clocks. The [sync engine](cloud.md#sync-cv-10) overlaps rounds and imports operations idempotently.

### Legacy `pull_operations(ws uuid, since_lamport bigint default 0, "limit" int default 500) returns jsonb`
Returns operations with `lamport > since_lamport`, ordered by `(lamport, id)`, `limit` clamped to 1..1000:
```json
{"operations":[{"id":"...","workspace_id":"...","kind":"create","lamport":1,"created_at":"2026-12-21T10:00:00.000Z","branch_id":"...", "...":"..."}],
 "has_more":false,"next_since_lamport":1}
```
Operations are contract JSON (null fields explicit, ms-precision UTC timestamps) plus `branch_id`. Devices can share a lamport value, so apply idempotently by `id`; when `has_more` is true continue from `next_since_lamport - 1`.

Supabase client example: `supabase.rpc('pull_operations', params: {'ws': id, 'since_lamport': 0, 'limit': 500})`.

### `version_hash` (CV-14, migration `20261221000008`)
Operations may carry the contract field `version_hash` (the tamper-evident hash of the version they created; see `docs/core/integrity.md`). `push_operations` stores it in `operations.version_hash` and `versions.version_hash`, and `pull_operations` returns it when present. A malformed value is `rejected` with `invalid_argument`. Operations without it are still accepted (older clients). The column is **write-once for everyone, including the service role**. The service role may only fill in a missing hash. Server-side recomputation is a follow-up.

The first operation a device applies at the workspace root has `parent_version_id: null`. The root version exists only on clients.

## Running the tests locally (no Docker, no Supabase CLI)

Needs a PostgreSQL 14+ server with a superuser (the script creates roles `anon`, `authenticated`, `service_role`) and `psql`:
```sh
PGHOST=127.0.0.1 PGPORT=5432 PGUSER=postgres supabase/tests/run_local.sh
# or let the script start/stop a throwaway cluster:
CV_START_TEMP_CLUSTER=1 supabase/tests/run_local.sh
```
It creates a `cv_test_<random>` database, loads `tests/stubs/supabase_stubs.sql` (TEST-ONLY stand-ins for `auth`, `storage`, roles, publication), the migrations, helpers and `seed.sql`, runs `tests/NN_*.sql` (each in a rolled-back transaction, simulating users via `cvt.as_user(uuid)` = `set role authenticated` + `request.jwt.claims`), prints PASS/FAIL, and drops the database. Roles are cluster-wide and left in place.

Coverage: RLS isolation, roles, member management, device ownership, immutability, path/hash/lamport CHECKs, composite FKs, manifests, push idempotency, pull ordering/paging, review uniqueness, storage policies, seed round-trip, version_hash storage/pull/write-once (08), sequence cursors and invitations (09), account and named project creation (10).

## Applying with the Supabase CLI
```sh
supabase start            # local stack (Docker)
supabase db reset         # migrations + seed.sql (demo@chronovault.test / demo-password)
supabase link --project-ref "$SUPABASE_PROJECT_REF" && supabase db push --remote
```

## Only verifiable on real Supabase
- Real `auth.users` columns/GoTrue behavior (the stub has a subset; the profile trigger on `auth.users` needs the `postgres` role).
- `storage.objects` policies with the real Storage API (`storage.foldername`, upsert/copy semantics, colon in keys) and the bucket size limit from `config.toml`.
- Realtime delivery through the `supabase_realtime` publication, PostgREST handling of `rpc` calls and the `"limit"` argument name, and the JWT `role` claim switching to `service_role` for the immutability bypass.
- Seed password hash (needs pgcrypto in `extensions`).
