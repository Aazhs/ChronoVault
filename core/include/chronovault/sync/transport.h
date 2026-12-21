#pragma once
// Sync transport abstraction (CV-05) plus an in-memory mock server/transport
// that several simulated devices can share (tests, C ABI and Flutter mocks).

#include "chronovault/model.h"

#include <atomic>
#include <memory>
#include <mutex>
#include <optional>
#include <string>
#include <unordered_map>
#include <unordered_set>
#include <vector>

namespace chronovault::sync {

enum class PushStatus { accepted, duplicate, rejected };

struct PushResult {
    std::string operation_id;
    PushStatus status = PushStatus::accepted;
    std::optional<Error> error;  // set when rejected
    bool uploaded_blob = false;  // transport confirms a new after_hash object
};

struct PullResult {
    std::vector<Operation> operations;
    std::string next_cursor;
};

class ISyncTransport {
public:
    virtual ~ISyncTransport() = default;
    /// Results are per operation, in batch order. A transport should stop at
    /// the first rejected operation: the result list may be a shorter prefix,
    /// operations without a result are retried later without penalty.
    /// A whole-call failure should use ErrorCode::transport_error.
    virtual Result<std::vector<PushResult>> push(const std::vector<Operation>& batch) = 0;
    /// Operations after `since_cursor` ("" = from the beginning). May include
    /// the caller's own operations (echo).
    virtual Result<PullResult> pull(const std::string& since_cursor) = 0;
};

/// In-memory "server": append-only operation log deduped by idempotency key.
class MockSyncServer {
public:
    std::vector<PushResult> push(const std::vector<Operation>& batch);
    Result<PullResult> pull(const std::string& since_cursor) const;
    /// Makes the server reject this operation id with `code` (non-retryable unless transport_error).
    void reject_operation(const std::string& id, ErrorCode code, std::string message = "rejected by server");
    std::vector<Operation> log() const;
    std::size_t log_size() const;

private:
    mutable std::mutex mu_;
    std::vector<Operation> log_;
    std::unordered_set<std::string> keys_;
    std::unordered_map<std::string, Error> rejections_;
};

/// Per-device view of a MockSyncServer with fault injection.
class MockSyncTransport final : public ISyncTransport {
public:
    explicit MockSyncTransport(std::shared_ptr<MockSyncServer> server) : server_(std::move(server)) {}

    Result<std::vector<PushResult>> push(const std::vector<Operation>& batch) override;
    Result<PullResult> pull(const std::string& since_cursor) override;

    void set_offline(bool offline) { offline_ = offline; }
    void fail_next_pushes(int n) { fail_pushes_ = n; }
    void fail_next_pulls(int n) { fail_pulls_ = n; }
    /// Server applies the push but the response is lost (transport_error to caller).
    void lose_next_push_responses(int n) { lose_responses_ = n; }
    /// Pull returns operations in reverse order (out-of-order delivery).
    void set_reverse_pull_order(bool reverse) { reverse_pull_ = reverse; }

    int push_calls() const { return push_calls_; }
    int pull_calls() const { return pull_calls_; }
    const std::shared_ptr<MockSyncServer>& server() const { return server_; }

private:
    std::shared_ptr<MockSyncServer> server_;
    std::atomic<bool> offline_{false};
    std::atomic<int> fail_pushes_{0};
    std::atomic<int> fail_pulls_{0};
    std::atomic<int> lose_responses_{0};
    std::atomic<bool> reverse_pull_{false};
    std::atomic<int> push_calls_{0};
    std::atomic<int> pull_calls_{0};
};

} // namespace chronovault::sync
