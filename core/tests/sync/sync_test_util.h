#pragma once
// Shared helpers for sync tests: op builder, temp dir, fake history sink.

#include "chronovault/log.h"
#include "chronovault/sync/engine.h"
#include "chronovault/uuid.h"
#include "test_harness.h"

#include <filesystem>
#include <map>
#include <set>

namespace cvt {

using namespace chronovault;
using namespace chronovault::sync;

struct TempDir {
    std::filesystem::path path;
    TempDir() : path(std::filesystem::temp_directory_path() / ("cv_sync_" + new_id())) {
        std::filesystem::create_directories(path);
    }
    ~TempDir() {
        std::error_code ec;
        std::filesystem::remove_all(path, ec);
    }
};

inline const std::string& ws() {
    static const std::string id = new_id();
    return id;
}

inline const std::string& dev() {
    static const std::string id = new_id();
    return id;
}

inline Operation make_op(const std::string& device, std::optional<std::string> parent, std::uint64_t lamport = 1,
                         const std::string& workspace = ws()) {
    Operation op;
    op.id = new_id();
    op.workspace_id = workspace;
    op.device_id = device;
    op.kind = OperationKind::edit;
    op.path = "a.txt";
    op.parent_version_id = std::move(parent);
    op.version_id = new_id();
    op.lamport = lamport;
    op.created_at = "2026-01-02T03:04:05.678Z";
    op.idempotency_key = "key-" + op.id;
    return op;
}

/// Linear-history fake of the version graph.
class FakeHistory final : public IHistorySink {
public:
    bool has_version(const std::string& id) const override { return versions_.count(id) != 0; }
    std::optional<std::string> head_version() const override { return head_; }
    Status apply_remote(const Operation& op) override {
        applied.push_back(op.id);
        versions_.insert(op.version_id);
        head_ = op.version_id;
        return {};
    }
    Result<Branch> create_conflict_branch(const std::string& base, const std::vector<Operation>& ops) override {
        Branch b;
        b.id = new_id();
        b.name = "conflict-" + std::to_string(branches.size() + 1);
        b.head_version_id = ops.back().version_id;
        if (!base.empty()) b.base_version_id = base;
        b.origin = BranchOrigin::conflict;
        b.created_at = "2026-01-02T03:04:05.678Z";
        for (const auto& o : ops) versions_.insert(o.version_id);
        branches.push_back({b, ops});
        return b;
    }
    /// A local commit (what the ops engine would do).
    void local_commit(const Operation& op) {
        versions_.insert(op.version_id);
        head_ = op.version_id;
    }

    std::vector<std::string> applied;
    std::vector<std::pair<Branch, std::vector<Operation>>> branches;

private:
    std::set<std::string> versions_;
    std::optional<std::string> head_;
};

} // namespace cvt
