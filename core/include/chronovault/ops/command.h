#pragma once
// Command pattern for workspace mutations (CV-02).
//
// A Command is constructed with everything it needs, validates preconditions in
// apply(), and can always be undone with revert(). Before mutating anything a
// command saves the prior content in the IContentStore, so revert() never
// depends on the workspace still holding the old bytes.
//
// State machine: new --apply()--> applied --revert()--> reverted
// (a reverted command may be applied again). apply() on an applied command or
// revert() on a non-applied command returns ErrorCode::invalid_state.
//
// Hashes are valid after a successful apply():
//   before_hash(): content hash of `path` before (nullopt if it did not exist)
//   after_hash():  content hash of the resulting file (nullopt after delete)

#include "chronovault/error.h"
#include "chronovault/model.h"
#include "chronovault/storage.h"

#include <memory>
#include <optional>
#include <string>

namespace chronovault {

class Command {
public:
    virtual ~Command() = default;

    Status apply();
    Status revert();

    OperationKind kind() const noexcept { return kind_; }
    const std::string& path() const noexcept { return path_; }
    const std::optional<std::string>& new_path() const noexcept { return new_path_; }
    const std::optional<std::string>& before_hash() const noexcept { return before_hash_; }
    const std::optional<std::string>& after_hash() const noexcept { return after_hash_; }
    bool applied() const noexcept { return applied_; }

protected:
    Command(OperationKind kind, IWorkspaceFs& fs, IContentStore& store, std::string path,
            std::optional<std::string> new_path = std::nullopt)
        : kind_(kind), fs_(fs), store_(store), path_(std::move(path)), new_path_(std::move(new_path)) {}

    virtual Status do_apply() = 0;
    virtual Status do_revert() = 0;

    OperationKind kind_;
    IWorkspaceFs& fs_;
    IContentStore& store_;
    std::string path_;
    std::optional<std::string> new_path_;
    std::optional<std::string> before_hash_;
    std::optional<std::string> after_hash_;

private:
    bool applied_ = false;
};

/// create: fails with already_exists if `path` exists. Revert deletes it.
std::unique_ptr<Command> make_create_command(IWorkspaceFs& fs, IContentStore& store, std::string path, Bytes content);
/// edit: `path` must exist. Revert restores the previous blob.
std::unique_ptr<Command> make_edit_command(IWorkspaceFs& fs, IContentStore& store, std::string path, Bytes content);
/// rename / move (same mechanics, `kind` is rename or move): `path` must exist,
/// `new_path` must not. Revert renames back.
std::unique_ptr<Command> make_rename_command(IWorkspaceFs& fs, IContentStore& store, OperationKind kind,
                                             std::string path, std::string new_path);
/// delete: `path` must exist. Content is kept in the store; revert recreates it.
std::unique_ptr<Command> make_delete_command(IWorkspaceFs& fs, IContentStore& store, std::string path);
/// restore: writes blob `blob_hash` (must be in the store) to `path`, creating
/// or overwriting. Revert restores the prior content, or deletes if absent.
std::unique_ptr<Command> make_restore_command(IWorkspaceFs& fs, IContentStore& store, std::string path,
                                              std::string blob_hash);

} // namespace chronovault
