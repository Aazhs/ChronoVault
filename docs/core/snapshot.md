# Snapshot and integrity layer (CV-04)

Module `cv_snapshot` (headers in `core/include/chronovault/snapshot/`, tests in `core/tests/snapshot/`).
Depends on `cv_foundation` and the vendored `cv_monocypher` library.

## Components

| Header | Purpose |
|---|---|
| `local_fs.h` | `LocalWorkspaceFs : IWorkspaceFs` over a real directory |
| `file_content_store.h` | `FileContentStore : IContentStore`, durable CAS |
| `cipher.h` | `IBlobCipher`, `make_xchacha20_cipher`, `NullCipher`, test-only `XorTestCipher` |
| `chunker.h` | `ChunkerConfig`, `chunk_sizes()` content-defined chunking |
| `manifest.h` | `SnapshotManifest`, `create_snapshot`, `restore_snapshot`, `read_file_from_manifest`, `diff_manifests`, JSON |

## LocalWorkspaceFs

Every path goes through `normalize_relative_path` + `resolve_in_workspace` (symlinks resolved, escape ->
`path_outside_workspace`). `write` is atomic: temp file `.cvtmp-*` in the target's directory, `fsync`, `rename`,
parent dir `fsync` (POSIX; Windows falls back to flush + rename). `rename` fails `already_exists` if the target
exists and creates parent dirs. `remove` refuses directories. `list_files` is recursive and sorted; it skips
ignored names (default `.chronovault`, `.DS_Store`; constructor parameter), `.cvtmp-*` leftovers, symlinked
directories, and symlinks that resolve outside the root. File symlinks resolving inside the root are listed.
Whole files are read into memory (IWorkspaceFs has no streaming API).

## FileContentStore layout and crash safety

```
<state_dir>/blobs/<first 2 hex>/<remaining 62 hex>   final blob (name from "sha256:<hex>")
<state_dir>/tmp/.cvtmp-*                              in-flight writes
```
* `put` hashes the plaintext, returns early if the blob exists (dedup, no rewrite), else writes a temp file in
  `tmp/`, fsyncs and renames it to the final name. A crash can only leave a temp file; a blob never appears at its
  final name with partial content.
* `open()` sweeps `tmp/` (one process per state dir is assumed). Stray temp files elsewhere are ignored since
  only exact hash names are blobs.
* `get` decrypts, re-hashes and returns `integrity_failure` on mismatch, `not_found` if absent.
  Bit-rot or tampering of a blob file is therefore always detected.

## Chunking

FastCDC-style gear rolling hash (fixed splitmix64-generated 256-entry table; changing it would change every
boundary, so it is frozen). Defaults: min 16 KiB, avg 64 KiB, max 256 KiB. Cutting starts at `min`; the hash
mask has `log2(avg)+2` high bits before `avg` and `log2(avg)-2` after it (normalized chunking); `max` forces a
cut. Files <= min are a single chunk; empty files have zero chunks. Configurable via `ChunkerConfig` (tests use
256/1024/4096). Inserting bytes near the start of a file changes only the first chunk or two; later chunks resync
and are deduplicated by the store. Chunk hashes are stored in the store under the plaintext hash, so identical
chunks dedup across files and versions.

## Manifest and canonical hashing

`SnapshotManifest` mirrors `SnapshotManifest`/`ManifestEntry` in `contracts/operation.schema.json`. Entries are
strictly sorted by path (byte order), paths canonical. `manifest_hash = content_hash(canonical bytes)` where:

```
cvmanifest1\n
for each entry in order:
  "E <len(path)> <path>\n"
  "<size> <file hash> <chunk count>\n"
  for each chunk: "<offset> <size> <chunk hash>\n"
```
Decimal integers, no padding; length-prefixed path makes it unambiguous. `id`, `created_at`, `version_id`,
`workspace_id` are not hashed, so identical trees give identical `manifest_hash`.

`manifest_from_json` / `verify_manifest` check: UUID/hash formats, normalized sorted unique paths, contiguous
chunk offsets summing to `size`, `total_size`, and `manifest_hash`. Shape/type errors -> `serialization_error`;
any semantic or hash mismatch -> `integrity_failure`.

## Snapshot / restore

* `create_snapshot(fs, store, workspace_id, version_id, ctx, chunker)`: progress `"scan"` (files) then
  `"hash"` (bytes done/total); `check_cancel()` between files and between chunks; cancellation returns
  `cancelled` and no manifest (already stored chunks remain as harmless unreferenced blobs).
* `restore_snapshot(m, store, fs, ctx, {path, remove_extraneous})`: verifies the manifest, pre-flights that all
  chunks exist (nothing written otherwise), verifies each chunk and file hash before the atomic write, skips
  files already identical. Files absent from the manifest are removed only with `remove_extraneous = true`
  (not allowed together with a single `path`).
* `read_file_from_manifest`, `manifest_hashes`, `diff_manifests` (added/removed/modified path lists).

## Snapshot deltas (CV-16)

`cv_snapshot` includes `delta_stats` in the manifest. It compares file paths
and plaintext hashes with the last successful snapshot of this workspace.
`manifests/latest` points to its UUID and advances after the new manifest is
written. A missing or unreadable baseline counts all current files as changed.
C++ callers of `create_snapshot` may pass a previous manifest explicitly.

- `logical_bytes_changed` sums the current sizes of added and modified files.
  Removed files contribute zero. Renaming to a new path counts that file once.
- `new_chunk_bytes` sums newly stored plaintext chunk sizes. `reused_chunk_bytes`
  sums existing chunks, including duplicates in the same scan and chunks
  already stored by an operation. Their sum equals `total_size` for the entire
  snapshot. An unchanged snapshot can therefore report zero changed bytes
  and full reuse.
- `uploaded_bytes` and `unavailable_blobs` are zero for local snapshots.
  [Sync receipts](sync.md#delta-statistics-cv-16) account for network uploads.

The counters are advisory and excluded from the canonical manifest hash.
Older manifests without counters still load.

## Encryption boundary

The same `FileContentStore` handles operation content and snapshot chunks.
`NullCipher` preserves plaintext for legacy workspaces, with the bare SHA-256
hex digest as the remote address. `XorTestCipher` is test-only. Encrypted
workspaces use [Monocypher 4.0.3](../../core/third_party/monocypher/README.md)
built from vendored C sources. The build also links Security on Apple platforms
or bcrypt on Windows. No crypto library installation is required.

### CVB1 format

HKDF-SHA-512 derives 80 bytes from the 32-byte random workspace key, using
the lowercase canonical workspace UUID as salt and `ChronoVault/blob/CVB1`
as info (both ASCII without NUL). The first 32 bytes key XChaCha20-Poly1305,
the next 32 key HMAC-SHA-512, and the final 16 form a public identifier.
The ABI renders this identifier as `cvb1:` followed by lowercase hex.
The cipher wipes the derived material on destruction.

| Byte offset | Bytes | Meaning |
|---:|---:|---|
| 0 | 4 | ASCII `CVB1` |
| 4 | 16 | Raw key identifier |
| 20 | 24 | Random nonce |
| 44 | 16 | Poly1305 authentication tag |
| 60 | remainder | Ciphertext, possibly empty |

Every encryption uses a fresh nonce from SecRandomCopyBytes (macOS/iOS),
BCryptGenRandom (Windows) or /dev/urandom (Linux/Android). Failure to obtain
randomness fails the operation. The first 44 bytes are authenticated as
associated data. The remote object name is the first 32 bytes of HMAC-SHA-512
over the ASCII plaintext content hash including `sha256:`, encoded as
64 lowercase hex characters. The expected content hash always comes from
the caller. Both [transfer directions](workspace.md#blob-transfer-through-abi-v1)
authenticate and rehash the plaintext. Invalid headers, wrong keys, truncation
and tampering return `crypto_error`. A valid blob supplied for a different hash
returns `integrity_failure`. Neither failure publishes downloaded bytes.

### Scope and key lifecycle

Encryption covers stored and transferred blob bytes. The working tree,
local hash names, manifests and operation metadata remain readable. The
address hides the digest in the object name, but the existing operation
protocol still discloses plaintext hashes and allows guessed-content checks.
Size, deduplication and access patterns remain visible.

The host must generate a high-entropy key, wrap it per authorized device or
member, provide secure storage and recovery, and use encrypted open on each
device. This core does not store or recover the workspace key. In-place
migration and rotation are not implemented. A future rotation should stage
a new key and store, re-encrypt and verify all reachable history and chunks,
upload under the new addresses, and switch devices only after verification.
Keep old keys and objects until recovery and rollback are no longer needed.
