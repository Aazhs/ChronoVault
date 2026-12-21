# Error codes (frozen at M1)

Numeric values are part of the C ABI (`core/include/chronovault/chronovault_c.h`) and
`chronovault::ErrorCode`. String names appear in JSON `ErrorResponse.error.code`.
Never renumber; only append.

| Code | Name | Meaning | Retryable | Suggested UX |
|-----:|------|---------|-----------|--------------|
| 0 | `ok` | Success | – | – |
| 1 | `invalid_argument` | Malformed input or JSON field | no | Show validation message |
| 2 | `not_found` | File, version, branch or blob missing | no | "Item no longer exists" |
| 3 | `already_exists` | Target path/branch already exists | no | Ask for another name |
| 4 | `io_error` | Filesystem failure | maybe | "Couldn't access file" + retry |
| 5 | `path_outside_workspace` | Absolute path, `..`, or symlink escape | no | Block, explain workspace boundary |
| 6 | `integrity_failure` | Hash mismatch, corrupt manifest, bad parent link, broken version hash chain or forged `version_hash` (CV-14) | no | Recovery center warning |
| 7 | `stack_underflow` | Undo/redo with empty stack | no | Disable button (should not reach user) |
| 8 | `invalid_state` | Operation invalid in current state | no | Refresh state |
| 9 | `cycle_detected` | Version graph invariant violation | no | Report bug |
| 10 | `conflict` | Divergent history (converted to a branch); undo/redo/checkout refused because it would overwrite newer or unrecorded content | no | Conflict notification |
| 11 | `cancelled` | User cancelled long operation | no | Silent |
| 12 | `serialization_error` | JSON encode/decode failure | no | Report bug |
| 13 | `unsupported` | Feature unavailable on this platform/build | no | Hide feature |
| 14 | `transport_error` | Network/sync transport failure | yes | Offline indicator + retry |
| 15 | `crypto_error` | Blob authentication failure, wrong workspace key or encryption mode mismatch | no | Security warning |
| 99 | `internal` | Unexpected failure | no | Generic error + crash report hook |
