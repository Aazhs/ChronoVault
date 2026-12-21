#include "chronovault/ops/command.h"

#include "chronovault/path_guard.h"

namespace chronovault {

Status Command::apply() {
    if (applied_) return Status(ErrorCode::invalid_state, "command already applied");
    auto p = normalize_relative_path(path_);
    CV_RETURN_IF_ERROR(p);
    path_ = *p;
    if (new_path_) {
        auto np = normalize_relative_path(*new_path_);
        CV_RETURN_IF_ERROR(np);
        new_path_ = *np;
    }
    before_hash_.reset();
    after_hash_.reset();
    Status st = do_apply();
    if (st.ok()) applied_ = true;
    return st;
}

Status Command::revert() {
    if (!applied_) return Status(ErrorCode::invalid_state, "command is not applied");
    Status st = do_revert();
    if (st.ok()) applied_ = false;
    return st;
}

namespace {

// Writes the blob `hash` to `path`; refuses to overwrite when `must_be_absent`.
Status write_blob(IWorkspaceFs& fs, const IContentStore& store, const std::string& path, const std::string& hash,
                  bool must_be_absent) {
    if (must_be_absent && fs.exists(path)) {
        return Status(ErrorCode::already_exists, "cannot revert, path now exists: " + path);
    }
    auto bytes = store.get(hash);
    CV_RETURN_IF_ERROR(bytes);
    return fs.write(path, *bytes);
}

class CreateCommand final : public Command {
public:
    CreateCommand(IWorkspaceFs& fs, IContentStore& store, std::string path, Bytes content)
        : Command(OperationKind::create, fs, store, std::move(path)), content_(std::move(content)) {}

protected:
    Status do_apply() override {
        if (fs_.exists(path_)) return Status(ErrorCode::already_exists, "path already exists: " + path_);
        auto h = store_.put(content_);
        CV_RETURN_IF_ERROR(h);
        CV_RETURN_IF_ERROR(fs_.write(path_, content_));
        after_hash_ = *h;
        return {};
    }
    Status do_revert() override { return fs_.remove(path_); }

private:
    Bytes content_;
};

class EditCommand final : public Command {
public:
    EditCommand(IWorkspaceFs& fs, IContentStore& store, std::string path, Bytes content)
        : Command(OperationKind::edit, fs, store, std::move(path)), content_(std::move(content)) {}

protected:
    Status do_apply() override {
        auto prior = fs_.read(path_);
        CV_RETURN_IF_ERROR(prior);  // not_found if absent
        auto before = store_.put(*prior);
        CV_RETURN_IF_ERROR(before);
        auto after = store_.put(content_);
        CV_RETURN_IF_ERROR(after);
        CV_RETURN_IF_ERROR(fs_.write(path_, content_));
        before_hash_ = *before;
        after_hash_ = *after;
        return {};
    }
    Status do_revert() override { return write_blob(fs_, store_, path_, *before_hash_, false); }

private:
    Bytes content_;
};

class RenameCommand final : public Command {
public:
    RenameCommand(OperationKind kind, IWorkspaceFs& fs, IContentStore& store, std::string path, std::string new_path)
        : Command(kind, fs, store, std::move(path), std::move(new_path)) {}

protected:
    Status do_apply() override {
        if (path_ == *new_path_) return Status(ErrorCode::invalid_argument, "source and target are identical");
        auto data = fs_.read(path_);
        CV_RETURN_IF_ERROR(data);  // not_found
        if (fs_.exists(*new_path_)) return Status(ErrorCode::already_exists, "target exists: " + *new_path_);
        auto h = store_.put(*data);
        CV_RETURN_IF_ERROR(h);
        CV_RETURN_IF_ERROR(fs_.rename(path_, *new_path_));
        before_hash_ = *h;
        after_hash_ = *h;
        return {};
    }
    Status do_revert() override { return fs_.rename(*new_path_, path_); }
};

class DeleteCommand final : public Command {
public:
    DeleteCommand(IWorkspaceFs& fs, IContentStore& store, std::string path)
        : Command(OperationKind::del, fs, store, std::move(path)) {}

protected:
    Status do_apply() override {
        auto data = fs_.read(path_);
        CV_RETURN_IF_ERROR(data);  // not_found
        auto h = store_.put(*data);
        CV_RETURN_IF_ERROR(h);
        CV_RETURN_IF_ERROR(fs_.remove(path_));
        before_hash_ = *h;
        return {};
    }
    Status do_revert() override { return write_blob(fs_, store_, path_, *before_hash_, true); }
};

class RestoreCommand final : public Command {
public:
    RestoreCommand(IWorkspaceFs& fs, IContentStore& store, std::string path, std::string blob_hash)
        : Command(OperationKind::restore, fs, store, std::move(path)), blob_hash_(std::move(blob_hash)) {}

protected:
    Status do_apply() override {
        auto target = store_.get(blob_hash_);
        CV_RETURN_IF_ERROR(target);
        std::optional<std::string> before;
        if (fs_.exists(path_)) {
            auto prior = fs_.read(path_);
            CV_RETURN_IF_ERROR(prior);
            auto h = store_.put(*prior);
            CV_RETURN_IF_ERROR(h);
            before = *h;
        }
        CV_RETURN_IF_ERROR(fs_.write(path_, *target));
        before_hash_ = before;
        after_hash_ = blob_hash_;
        return {};
    }
    Status do_revert() override {
        if (before_hash_) return write_blob(fs_, store_, path_, *before_hash_, false);
        return fs_.remove(path_);
    }

private:
    std::string blob_hash_;
};

} // namespace

std::unique_ptr<Command> make_create_command(IWorkspaceFs& fs, IContentStore& store, std::string path, Bytes content) {
    return std::make_unique<CreateCommand>(fs, store, std::move(path), std::move(content));
}
std::unique_ptr<Command> make_edit_command(IWorkspaceFs& fs, IContentStore& store, std::string path, Bytes content) {
    return std::make_unique<EditCommand>(fs, store, std::move(path), std::move(content));
}
std::unique_ptr<Command> make_rename_command(IWorkspaceFs& fs, IContentStore& store, OperationKind kind,
                                             std::string path, std::string new_path) {
    return std::make_unique<RenameCommand>(kind == OperationKind::move ? OperationKind::move : OperationKind::rename,
                                           fs, store, std::move(path), std::move(new_path));
}
std::unique_ptr<Command> make_delete_command(IWorkspaceFs& fs, IContentStore& store, std::string path) {
    return std::make_unique<DeleteCommand>(fs, store, std::move(path));
}
std::unique_ptr<Command> make_restore_command(IWorkspaceFs& fs, IContentStore& store, std::string path,
                                              std::string blob_hash) {
    return std::make_unique<RestoreCommand>(fs, store, std::move(path), std::move(blob_hash));
}

} // namespace chronovault
