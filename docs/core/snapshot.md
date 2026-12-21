# Snapshot and integrity layer (CV-04)

Module `cv_snapshot` (headers in `core/include/chronovault/snapshot/`, tests in `core/tests/snapshot/`).
Depends only on `cv_foundation`.

## Components

| Header | Purpose |
|---|---|
| `local_fs.h` | `LocalWorkspaceFs : IWorkspaceFs` over a real directory |
| `file_content_store.h` | `FileContentStore : IContentStore`, durable CAS |
| `cipher.h` | `IBlobCipher`, `NullCipher`, test-only `XorTestCipher` |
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

## Encryption boundary

`FileContentStore` takes an `IBlobCipher`. Content hashes are always of plaintext; only `encrypt(plaintext)` is
written to disk (and is what a cloud uploader should send). Decrypt failure -> `crypto_error`; successful
decrypt with wrong hash -> `integrity_failure`. `NullCipher` is identity. `XorTestCipher` is **TEST ONLY and not
secure**; production must plug in a platform AEAD (AES-256-GCM or ChaCha20-Poly1305) with per-blob nonces.
