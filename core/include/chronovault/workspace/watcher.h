#pragma once
// Opt-in capture of external saves. See docs/core/capture.md.

#include "chronovault/cancel.h"
#include "chronovault/snapshot/local_fs.h"

#include <chrono>
#include <condition_variable>
#include <map>
#include <memory>
#include <mutex>
#include <thread>

namespace chronovault {

class Workspace;

/// Shared by initial adoption, workspace scans and external watcher hints.
bool ignore_workspace_entry(std::string_view name, bool directory);

struct WatchEvent {
    std::string path;  // canonical workspace-relative path
    bool removed = false;
    bool refresh_only = false;  // periodic check, preserve any existing debounce deadline
};

/// Implementations return hints. The workspace checks paths and reads the
/// final on-disk state itself. Full scans must include unchanged files too.
class IWorkspaceWatcher {
public:
    virtual ~IWorkspaceWatcher() = default;
    virtual Result<std::vector<WatchEvent>> poll(const LocalWorkspaceFs& fs, bool full_scan,
                                                 const CancelToken& cancel) = 0;
};

/// Portable, foreground-friendly adapter. Never follows directory symlinks.
class PollingWorkspaceWatcher final : public IWorkspaceWatcher {
public:
    Result<std::vector<WatchEvent>> poll(const LocalWorkspaceFs& fs, bool full_scan,
                                         const CancelToken& cancel) override;

private:
    using Stamp = std::pair<std::uint64_t, std::filesystem::file_time_type>;
    std::map<std::string, Stamp> known_;
    bool initialized_ = false;
};

struct CaptureOptions {
    std::chrono::milliseconds poll_interval{1000};
    std::chrono::milliseconds debounce{500};
    std::chrono::milliseconds rescan_interval{60000};
    std::uint64_t max_file_bytes = 32 * 1024 * 1024;
    std::size_t max_files_per_poll = 64;
    Status validate() const;
};

struct CaptureStatus {
    bool running = false;
    bool paused = false;
    std::size_t pending = 0;
    std::uint64_t captured = 0;
    std::uint64_t skipped = 0;
    std::uint64_t errors = 0;
    std::optional<Error> last_error;
};

/// The workspace must outlive this object. Call start() for an automatic
/// worker, or drive poll() manually on a host timer. Destruction joins it.
class AutoCapture {
public:
    using Clock = std::chrono::steady_clock;
    AutoCapture(Workspace& ws, CaptureOptions options = {}, std::unique_ptr<IWorkspaceWatcher> watcher = {});
    ~AutoCapture();
    Status start();
    Status poll(Clock::time_point now);
    /// Interrupt an in-progress scan and request worker exit. Destroy to join.
    void request_stop();
    void pause();
    void resume();
    CaptureStatus status() const;

private:
    struct Pending {
        Clock::time_point due;
        bool removed;
        bool refresh_only;
    };
    void run() noexcept;
    void failed(const Error& error);

    Workspace& ws_;
    CaptureOptions options_;
    std::unique_ptr<IWorkspaceWatcher> watcher_;
    CancelToken cancel_;
    mutable std::mutex mu_;
    std::condition_variable wake_;
    std::thread worker_;
    CaptureStatus status_;
    std::optional<Clock::time_point> next_rescan_;
    std::map<std::string, Pending> pending_;
};

} // namespace chronovault
