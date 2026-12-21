#pragma once
// Tamper-evident history (CV-14).
//
// Every version carries
//   operation_hash = sha256(canonical bytes of the operation that created it)
//   version_hash   = sha256(canonical bytes of: version id, lamport,
//                    operation id, operation_hash, sorted parent version_hashes)
// so a version's hash commits to its whole ancestry (Merkle/Git style).
// Changing any byte of any recorded operation, or any parent link, changes
// the hash of that version and of every descendant.
//
// Deliberately NOT hashed: Version.label (display text), Version.branch_id
// (a conflict import lands on a branch id chosen by the importing device),
// Version.created_at (bound through the operation's own created_at; the root
// has none so every device derives the same root hash) and manifest_id
// (versions are operation-based; snapshots are separate). Operation.version_hash
// is excluded from operation_hash because it is derived from it.
//
// Canonical encoding: an ASCII header line, then one line per field,
//   "<name> <byte length> <value>\n"
// with absent optional values written as "<name> -\n". Length prefixes make
// the encoding unambiguous for any value bytes. Integers are decimal. This
// format is frozen: changing it changes every hash (bump the header instead).

#include "chronovault/model.h"

#include <string>
#include <vector>

namespace chronovault {

/// "cvop1\n" + fields of `op` except version_hash.
std::string canonical_operation_bytes(const Operation& op);
/// content_hash(canonical_operation_bytes(op)).
std::string operation_hash(const Operation& op);

/// "cvversion1\n" + id, lamport, operation_id, operation_hash and the parent
/// hashes in sorted order. `parent_hashes` must be the parents' version_hash.
std::string canonical_version_bytes(const Version& v, std::vector<std::string> parent_hashes);
std::string compute_version_hash(const Version& v, std::vector<std::string> parent_hashes);

} // namespace chronovault
