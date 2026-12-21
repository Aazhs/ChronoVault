# Cloud sync, accounts and AI review (CV-10, CV-11, CV-13)

How the Flutter app talks to the native core and to Supabase, and how to deploy and verify the cloud side.

## Production project

| Item | Value |
|---|---|
| Supabase project | `chronovault` (ref `mpnnkmdhvvijcvdvdehf`, region `ap-south-1`) |
| API URL | `https://mpnnkmdhvvijcvdvdehf.supabase.co` |
| Client key | publishable key, compiled into the app as the default in `app/lib/cloud/cloud_config.dart` (safe to ship: every table has RLS) |
| Migrations | `supabase/migrations/…000001` to `…000009`, all applied |
| Edge Function | `review-version` (JWT verified), secret `GEMINI_API_KEY` set |
| MCP | the hosted Supabase MCP (`https://mcp.supabase.com/mcp?project_ref=mpnnkmdhvvijcvdvdehf`) is registered for T3 agents |

Never commit the service-role key, the database password or the Gemini key. The app only ever holds the publishable key.

Build-time overrides:

```sh
flutter run --dart-define=SUPABASE_URL=http://127.0.0.1:54321 --dart-define=SUPABASE_ANON_KEY=<local anon key>  # local stack
flutter run --dart-define=CV_CLOUD=off      # no cloud at all
flutter run --dart-define=CV_CORE=mock      # in-memory demo core instead of libchronovault
```

## Native core in the app (CV-11)

`lib/core/factory/core_factory.dart` picks `FfiCoreService` when `libchronovault` loads and its ABI version is 1, and falls back to `MockCoreService` otherwise. Settings → Diagnostics shows which one runs and why.

- **Library lookup** (`lib/core/ffi/native_bindings.dart`): an explicit path, `--dart-define=CV_LIB_PATH`, the `CHRONOVAULT_LIB` environment variable, next to the executable or in the macOS app bundle's `Frameworks/`, then the bare name for the OS loader (Android `jniLibs`, rpath).
- **Threading:** every native call runs on one long-lived worker isolate, so the UI isolate never blocks. The engine pointer lives only there. Progress callbacks run on the worker thread through an isolate-local `NativeCallable` and are forwarded as messages. Cancel tokens are created and cancelled from the UI isolate (`cv_cancel_token_cancel` is thread-safe).
- **Errors:** a non-zero `cv_status` becomes `CoreException` with the code parsed from the error JSON. `conflict` (checkout/undo/redo would overwrite unrecorded edits) has its own message in the UI.
- **Workspace identity:** the app opens with `cv_engine_open_workspace`. A folder linked to a cloud workspace is opened with that workspace's id, so every device shares one root version.
- **State directory:** `<app support>/chronovault/state-<sha256(root)[0:16]>`. It's keyed by a stable hash so the history is found again on the next launch.
- **Text at a version** (`CoreService.readTextAt`, used by the time-travel scrubber) is built from `cv_compare(root, version)`, so it needs no new ABI.

To run the desktop app on the real core during development:

```sh
cmake -S . -B build -DCMAKE_BUILD_TYPE=Release && cmake --build build --target chronovault -j
CHRONOVAULT_LIB=$PWD/build/bin/libchronovault.dylib flutter run -d macos   # from app/
```

## Sync (CV-10)

`lib/cloud/` holds the cloud code:

| File | Role |
|---|---|
| `cloud_repository.dart` | The interface every feature uses: auth, devices, workspaces, members, push/pull, Realtime, blobs, review. |
| `supabase_cloud_repository.dart` | Supabase implementation. Uses RLS-protected tables and RPCs only. |
| `fake_cloud_repository.dart` | An in-memory server with the same contract. Used by tests and as a reference. |
| `sync_engine.dart` | One sync round: push, pull, then materialize. |
| `cloud_providers.dart` | Riverpod providers and `SyncController`, which handles auto-sync, backoff and status. |

One sync round:

1. **Push.** Upload the content of pending operations whose file still has that content. Blobs are content-addressed at `snapshots/<workspace>/<64 hex>`. Then call `push_operations`, then `cv_sync_ack` the operations the server stored (accepted or duplicate). Rejected operations stay queued and are shown on the Sync page.
2. **Pull.** Call `pull_operations_by_seq` from the stored cursor, minus an overlap of 50, then `cv_sync_import`. Divergent chains become conflict branches in the core and are never overwritten.
3. **Materialize.** Imported operations that fast-forward the current branch update the working tree. A file is only written if it had no unrecorded local edits. Every downloaded blob is checked against its SHA-256, and files are written atomically. Anything skipped is listed as "needs attention".

**Why `server_seq`** (migration `000009`): a pull cursor based on Lamport clocks can miss operations from a device that was offline, because its Lamport values can be lower than the cursor. `operations.server_seq` is assigned when a row is inserted. Causal order is kept because an operation is only pushed after its parents were pulled. The SQL test `09_sync_seq_members.sql` reproduces the miss with the old RPC.

**When sync runs:** two seconds after a local change, on a Realtime insert from another device, when the network comes back, on "Sync now", and on retry with exponential backoff (5 s doubling up to 5 min). Turn off "Sync automatically" to sync only on demand.

**Membership:** owners invite existing accounts by email with `invite_member(ws, invitee_email, member_role)`. The Sync page lists members through `workspace_member_list(ws)`, which exposes co-members' emails for that workspace only. Viewers can pull but not push; the server rejects their pushes and the UI explains why.

The native [blob transfer API](core/workspace.md#blob-transfer-through-abi-v1) supports encrypted uploads and downloads. The Flutter sync engine still uses the working tree and checks content against the hashes in history. This has two limits.

- Checking out an old *remote* version on another device still needs that content in the core's local store.
- Blobs are stored in plaintext in a private, RLS-protected bucket until the app integrates encrypted open, key management and the blob calls.

## AI Version Review (CV-13)

Flow: Compare → AI review. Nothing is sent until the user has turned on consent in Settings, seen the preview and pressed **Run review**.

- **Client** (`lib/review/`): `ReviewRequest.fromComparison` sends only the changed lines plus 3 lines of context, never whole files. It caps a review at 40 files, 400 lines per file and 60 000 characters. Likely secrets are always withheld: `.env*`, keys and certificates, `id_rsa`, files named `secrets` or `credentials`, `.npmrc` and `.netrc`. Signed out, the app uses an offline heuristic reviewer, so nothing leaves the device.
- **Server** (`supabase/functions/review-version/`): the function verifies the JWT and workspace membership, then checks the `version_reviews` cache. On a miss it calls Gemini with structured JSON output. The primary model is `gemini-3.5-flash`; on 429 or 5xx it retries, then falls back to `gemini-3.5-flash-lite`. It validates the output and caches it. The provider, model and prompt version are stored with every review. The diff is passed to the model as data, never as instructions.
- **Rules:** a review is advisory only. It never changes files, and the exact diff is shown next to it.

Change the model without redeploying:

```sh
supabase secrets set --remote=<ref> GEMINI_MODEL=gemini-3.8-flash --yes
```

## Deploying

```sh
export SUPABASE_ACCESS_TOKEN=...            # personal access token
export SUPABASE_DB_PASSWORD=...             # database password
supabase link --project-ref mpnnkmdhvvijcvdvdehf
supabase db push --remote --yes
supabase functions deploy review-version --remote=mpnnkmdhvvijcvdvdehf --use-api --yes
supabase secrets set --remote=mpnnkmdhvvijcvdvdehf GEMINI_API_KEY=... --yes   # once
```

`.github/workflows/supabase-deploy.yml` runs the same commands from GitHub (Actions → Deploy Supabase → Run workflow, on `main`). Its secrets (`SUPABASE_ACCESS_TOKEN`, `SUPABASE_DB_PASSWORD`, `SUPABASE_PROJECT_REF`) live in the `production` environment, which only the `main` branch can deploy from, so PR branches cannot read them. Rotate the access token in the Supabase dashboard and update it with `gh secret set SUPABASE_ACCESS_TOKEN --env production`.

## Verifying

| Check | Command | Needs |
|---|---|---|
| FFI adapter on the real core | `flutter test test/core/ffi_core_service_test.dart` | built libchronovault |
| Two-device sync, fake server | `flutter test test/cloud/sync_engine_test.dart` | built libchronovault |
| SQL, including `server_seq` and invites | `CV_START_TEMP_CLUSTER=1 bash supabase/tests/run_local.sh` | PostgreSQL |
| Edge Function logic | `deno test supabase/functions/review-version/review_test.ts` | Deno |
| **Live M3 on production** | `SUPABASE_URL=… SUPABASE_ANON_KEY=… SUPABASE_SERVICE_ROLE_KEY=… scripts/live_smoke.sh` | network, service-role key |

The live script creates two throwaway, pre-confirmed users with the Admin API. It runs two native-core devices through real Postgres, Storage, RLS and the Gemini Edge Function, then deletes the users, their workspaces and their blobs. Last run: 2026-12-21, passed in 14 s.
