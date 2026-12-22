# Cloud sync, accounts and AI review (CV-10, CV-11, CV-13, CV-15)

For the steps on a laptop and phone, see the [user guide](user-guide.md#open-a-laptop-project-on-your-phone). This page covers the implementation, deployment and verification of sync and AI review.

## Production project

| Item | Value |
|---|---|
| Supabase project | `chronovault` (ref `mpnnkmdhvvijcvdvdehf`, region `ap-south-1`) |
| API URL | `https://mpnnkmdhvvijcvdvdehf.supabase.co` |
| Client key | publishable key, compiled into the app as the default in `app/lib/cloud/cloud_config.dart` (safe to ship: every table has RLS) |
| Migrations | Apply [all migrations](../supabase/migrations) in timestamp order, including account keys and named folder workspaces. |
| Edge Function | `review-version` requires an authenticated session and a server-side `GEMINI_API_KEY`. |

Never commit the service-role key, the database password or the Gemini key. The app only ever holds the publishable key.

Build-time overrides:

```sh
flutter run --dart-define=SUPABASE_URL=http://127.0.0.1:54321 --dart-define=SUPABASE_ANON_KEY="$SUPABASE_ANON_KEY"  # local stack
flutter run --dart-define=CV_CLOUD=off      # no cloud at all
flutter run --dart-define=CV_CORE=mock      # in-memory demo core instead of libchronovault
```

## Native core in the app (CV-11)

Native builds require `FfiCoreService` and ABI version 1. Web previews and explicit `CV_CORE=mock` demos use `MockCoreService`. Settings → Diagnostics shows the active backend.

- **Library lookup** uses the [Flutter code asset](releases.md) in both isolates. Debug builds and tests also accept an explicit library path, `--dart-define=CV_LIB_PATH`, or `CHRONOVAULT_LIB`, in that order. An invalid override fails initialization.
- **Threading:** every native call runs on one long-lived worker isolate, so the UI isolate never blocks. The engine pointer lives only there. Progress callbacks run on the worker thread through an isolate-local `NativeCallable` and are forwarded as messages. Cancel tokens are created and cancelled from the UI isolate (`cv_cancel_token_cancel` is thread-safe).
- **Errors:** a non-zero `cv_status` becomes `CoreException` with the code parsed from the error JSON. `conflict` (checkout/undo/redo would overwrite unrecorded edits) has its own message in the UI.
- **Workspace identity:** the app passes the linked workspace UUID to the native open call so every device shares one root version. A fresh cloud join uses `cv_engine_open_workspace_encrypted` after unlock when the library supports it. Existing stores retain their original mode.
- **State directory:** `<app support>/chronovault/state-<sha256(root)[0:16]>`. It's keyed by a stable hash so the history is found again on the next launch.
- **Text at a version** (`CoreService.readTextAt`, used by the time-travel scrubber) is built from `cv_compare(root, version)`, so it needs no new ABI.

Run `flutter run -d macos` from `app/` to use the packaged core during development.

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

1. **Push.** Export the referenced encrypted revisions from the native store when available. The fallback adapter can upload only matching content still in the working tree. Encrypted blobs are addressed at `snapshots/<workspace>/<64 hex HMAC>`. Then call `push_operations`, then `cv_sync_ack` the operations the server stored (accepted or duplicate). Rejected operations stay queued and are shown on the Sync page.
2. **Pull.** Call `pull_operations_by_seq` from the stored cursor, minus an overlap of 50. Authenticate the operation envelopes, download and verify the required content, then call `cv_sync_import`. Divergent chains become conflict branches in the core and are never overwritten.
3. **Materialize.** Imported operations that fast-forward the current branch update the working tree. A file is only written if it had no unrecorded local edits. Every downloaded blob is checked against its SHA-256, and files are written atomically. Anything skipped is listed as "needs attention".

**Why `server_seq`** (migration `000009`): a pull cursor based on Lamport clocks can miss operations from a device that was offline, because its Lamport values can be lower than the cursor. `operations.server_seq` is assigned when a row is inserted. Causal order is kept because an operation is only pushed after its parents were pulled. The SQL test `09_sync_seq_members.sql` reproduces the miss with the old RPC.

With **Sync automatically** on, an unlocked workspace syncs after linking, shortly after a local change, on remote inserts and when connectivity returns. The current client also checks for missed operations on app resume and Realtime reconnection. Retry delays start at five seconds and grow to five minutes. **Sync now** requests a round manually. Refreshing **Your workspaces** fetches the project list separately from the contents of the open project.

**Membership:** owners invite existing accounts by email with `invite_member(ws, invitee_email, member_role)`. The Sync page lists members through `workspace_member_list(ws)`, which exposes co-members' emails for that workspace only. Viewers can pull but not push; the server rejects their pushes and the UI explains why.

Encrypted native stores use the [ABI v1 blob transfer API](core/workspace.md#blob-transfer-through-abi-v1). The sync engine checks `cv_blob_info` addresses against the unlocked key, uploads verified `cv_blob_export` ciphertext for referenced revisions and calls `cv_blob_import` before history import. Historical checkout works for transferred revisions.

Local-first folders already have a plaintext state directory when linked. The core rejects in-place mode changes. These stores, older libraries and mock cores use the Dart CVB1 adapter to protect content in transit and in cloud storage. The adapter reads only current working-tree content matching history. Superseded content may be missing if a file changed before the first upload. Restoring an old remote version still needs that revision in the local core store.

## Sync byte accounting (CV-16)

**Sync → Advanced settings → Last sync** shows logical changes, new and reused content and confirmed upload sizes. Session totals accumulate completed rounds for the current sync controller. Incoming estimates appear separately. References with unavailable sizes are flagged and contribute zero. Snapshots report changed bytes and chunk reuse against the preceding snapshot. Operation sync counts whole files. The two sets of counters have different scopes.

The host keeps a receipt only when storage confirms a new immutable object. Existing objects and races lost to another uploader produce no receipt. For each batch, `SyncEngine` sends local `cv_sync_ack` the accepted or duplicate operation IDs and the corresponding successfully uploaded plaintext hashes. Each receipt is consumed at most once across batches. An empty receipt list tells the core that no new uploads were needed. The cloud sees only keyed addresses. Rejected operations remain queued.

The UI counts stored CVB1 bytes, including the 60-byte envelope. For plaintext local stores the Dart adapter supplies the ciphertext size. Transfer totals include actual storage writes even if an operation was subsequently rejected. The acknowledged change summary excludes those rejected operations. Pending queue queries are estimates and never increment totals. Cores without `delta_stats` retain the original acknowledgement and transfer counters.

See [native counter semantics](core/sync.md#delta-statistics-cv-16). Run `flutter test test/cloud/sync_engine_test.dart test/core/ffi_core_service_test.dart test/features/screens_test.dart` from `app/` to verify receipts and display.

## Encrypted sync and recovery (CV-15)

### Account and project selection

On sign-in, the Sync screen tries to connect the current folder unless the user previously stopped syncing it. A known folder keeps its workspace ID. Otherwise the default is the earliest workspace the account owns, with the UUID breaking ties. Shared memberships are never selected automatically. For a new owner, `create_account_workspace` creates **My workspace**.

**New workspace from folder** and **Sync this folder** request a separate named project via `create_folder_workspace` for an unlinked project. Reopening a recognized folder reuses its history. The client refuses to bind a folder with unrelated history to a different project. A mobile client opening a project from **Your workspaces** uses an app-local directory. Desktop users choose the destination. See the [database contracts](supabase.md#account-workspaces) for ownership checks.

### Unlock and recovery

- Each new workspace has its own random secret. The client stores a device copy in secure storage scoped to the member and workspace. It wraps the secret with a password-derived account key and saves the encrypted envelope with the new workspace.
- Another device signed into the same account can unlock the project without exchanging a recovery code. A restored session can use a saved device key. If the client needs the account key again, it asks the user to confirm the password.
- Owners can use **Sync → Advanced settings → Show recovery key** for a private backup. Older projects and invited members may have no account envelope. On a locked device, use **Import recovery key** or **Trouble unlocking?**, then **Save and unlock**. Import verifies available remote history before saving the key. Keep the code private and use a trusted channel for a member who needs it.
- **Lock sync** clears the active key and closes an encrypted native store. Local working files remain readable. **Stop syncing** preserves local history, the device key and the cloud copy, and prevents automatic relinking. **Start syncing** reconnects the folder. Disabling automatic sync only pauses automatic transfers.

### Cloud format and limits

The `WorkspaceCipher` boundary accepts authenticated encryption adapters. The Dart implementation uses the `cryptography` package's XChaCha20-Poly1305 and matches the native CVB1 test vector. One file forms one envelope. Each encryption uses a fresh 24-byte nonce. The authenticated header contains the format, key id and nonce, followed by the 16-byte authentication tag and ciphertext. Operation envelopes use a separate key and authenticate the RPC routing fields as well.

HKDF-SHA-512 with the lowercase workspace UUID as salt and `ChronoVault/blob/CVB1` as info derives 32 encryption bytes, 32 address-key bytes and a 16-byte public id. Object names are the first 32 bytes of HMAC-SHA-512 over the UTF-8 `sha256:<hex>` plaintext reference under the address key. Downloads must match the hash from authenticated history before import. The cloud sees equality within a workspace, sizes, membership, workspace names, operation kinds, identifiers, timing and version relationships. Opt-in AI review remains a separate disclosure of selected plaintext.

The existing RPC path field carries a `cv1/` prefix and a base64url envelope containing paths and original hashes. Renames use a target placeholder. Hash columns carry keyed references in the RPC's hash format. Decryption restores the original CV-14 records before core import. Envelopes exceeding the RPC's 4096-character path limit fail with the operation still queued. Wrong keys, tampering and legacy plaintext fail closed. Existing plaintext workspaces need a separate migration from a trusted copy before encrypted sync. Do not mix old and new clients.

### Rotation plan

Generation 1 is active. Rotation is planned and has no destructive UI. On member removal or suspected compromise, revoke cloud access first. A future owner-authorized rotation should generate an independent key for the next generation, provision it securely to remaining members' devices and verify a new recovery backup. Publish the new active generation atomically and reject old-generation writes. Keep old keys for reading history while re-encrypting blobs at new keyed addresses and publishing a new authenticated index for immutable operations. Resume interrupted migrations from verified checkpoints. Retire old keys only after devices and recovery backups can restore the complete history. Rotation cannot revoke previously copied plaintext or keys.

Run the native-backed Flutter suite from the repository root.

```sh
cmake -S . -B build && cmake --build build --target chronovault -j
cd app
flutter analyze
flutter test
```

## AI Version Review (CV-13)

Flow: Compare → AI review. Nothing is sent until the user has turned on consent in Settings, seen the preview and pressed **Run review**.

- **Client** (`lib/review/`): `ReviewRequest.fromComparison` sends only the changed lines plus 3 lines of context, never whole files. It caps a review at 40 files, 400 lines per file and 60 000 characters. Likely secrets are always withheld: `.env*`, keys and certificates, `id_rsa`, files named `secrets` or `credentials`, `.npmrc` and `.netrc`. Signed out, the app uses an offline heuristic reviewer, so nothing leaves the device.
- **Server** (`supabase/functions/review-version/`): the function verifies the JWT and workspace membership, then checks the `version_reviews` cache. On a miss it calls Gemini with structured JSON output. The primary model is `gemini-3.5-flash`; on 429 or 5xx it retries, then falls back to `gemini-3.5-flash-lite`. It validates the output and caches it. The provider, model and prompt version are stored with every review. The diff is passed to the model as data, never as instructions.
- **Rules:** a review is advisory only. It never changes files, and the exact diff is shown next to it.

Set a model override for the target project.

```sh
supabase secrets set --remote="$SUPABASE_PROJECT_REF" GEMINI_MODEL="$GEMINI_MODEL" --yes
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

### Native email confirmation links

Native builds send email confirmation links to `chronovault://auth-callback`.
The Android, iOS and macOS runners register that scheme, and
`supabase_flutter` exchanges the callback for the authenticated session. Keep
`chronovault://auth-callback` in the hosted project's Authentication URL
Configuration under **Additional Redirect URLs**. A different scheme can be
provided to the app with `CV_AUTH_REDIRECT_URI` and must be added to the same
Supabase allowlist.

The local `supabase/config.toml` already contains this callback. Existing
confirmation emails keep their original redirect, so create a new confirmation
email after changing the setting.

The [Deploy Supabase workflow](../.github/workflows/supabase-deploy.yml) runs on demand from `main`. It reads `SUPABASE_ACCESS_TOKEN`, `SUPABASE_DB_PASSWORD` and `SUPABASE_PROJECT_REF` from the production environment. Choose `verification_only` to run the named-folder test against the existing deployment without deploying changes. Choose `verify_folder_sync` to run that test after a deployment.

## Verifying

Run Flutter tests from `app/` and other commands from the repository root.

| Check | Command | Needs |
|---|---|---|
| FFI adapter on the real core | `flutter test test/core/ffi_core_service_test.dart` | CMake and a C++20 compiler |
| Two-device sync, fake server | `flutter test test/cloud/sync_engine_test.dart` | CMake and a C++20 compiler |
| SQL, including `server_seq` and invites | `CV_START_TEMP_CLUSTER=1 bash supabase/tests/run_local.sh` | PostgreSQL |
| Edge Function logic | `deno test supabase/functions/review-version/review_test.ts` | Deno |
| Account setup and named workspaces | `flutter test test/cloud/account_sync_test.dart test/features/sync_workspaces_test.dart` | Native build toolchain |
| Live project sync with two clients | `CV_LIVE_FOLDER_ONLY=1 bash scripts/live_smoke.sh` | Test project credentials and Flutter dependencies |
| Live sync, membership and AI review | `bash scripts/live_smoke.sh` | Test project credentials and configured Edge Function |

For live tests, run `flutter pub get` in `app/` first. Supply `SUPABASE_URL`, `SUPABASE_ANON_KEY` and `SUPABASE_SERVICE_ROLE_KEY` in a trusted test environment. The script creates temporary confirmed accounts and attempts to remove their blobs, workspaces and accounts on exit. The folder test uses one account on two clients. The full test uses two accounts.
