#include "chronovault/workspace/watcher.h"

#include "chronovault/path_guard.h"
#include "chronovault/workspace/workspace.h"

#include <algorithm>
#include <system_error>

namespace chronovault {

using namespace std::chrono_literals;

bool ignore_workspace_entry(std::string_view entry, bool directory) {
    std::string name(entry);
    // Temp names must also be excluded on case-insensitive volumes.
    for (auto& c : name) if (c >= 'A' && c <= 'Z') c = static_cast<char>(c - 'A' + 'a');
    if (directory && (name == ".cache" || name == ".dart_tool" || name == ".gradle" ||
                      name == "build" || name == "builds" || name.starts_with("build-") ||
                      name.starts_with("cmake-build-") || name == "deriveddata" ||
                      name == "node_modules" || name == "pods" || name == "target" ||
                      name == "__pycache__")) return true;
    return name == ".git" || name == ".chronovault" || name == ".ds_store" || name == "thumbs.db" ||
           name.starts_with(".cvtmp-") || name.starts_with("~$") || name.starts_with(".#") ||
           name.ends_with('~') || name.ends_with(".swp") || name.ends_with(".swo") ||
           name.ends_with(".tmp") || name.ends_with(".temp") || name.ends_with(".part") ||
           name.ends_with(".crdownload") || (name.starts_with('#') && name.ends_with('#'));
}

namespace {

bool ignored(std::string_view path) {
    while (!path.empty()) {
        auto slash = path.find('/');
        if (ignore_workspace_entry(path.substr(0, slash), slash != std::string_view::npos)) return true;
        if (slash == std::string_view::npos) break;
        path.remove_prefix(slash + 1);
    }
    return false;
}

} // namespace

Result<std::vector<WatchEvent>> PollingWorkspaceWatcher::poll(const LocalWorkspaceFs& fs, bool full_scan,
                                                              const CancelToken& cancel) {
    CV_RETURN_IF_ERROR(cancel.check());
    std::error_code ec;
    if (fs.root() == fs.root().root_path() || std::filesystem::canonical(fs.root(), ec) != fs.root() || ec)
        return Error{ErrorCode::path_outside_workspace, "watch root was removed or replaced"};
    auto files = fs.scan_files(LongOpContext{&cancel, {}}, true);
    CV_RETURN_IF_ERROR(files);
    std::map<std::string, Stamp> current;
    std::vector<WatchEvent> changes;
    for (const auto& f : *files) {
        CV_RETURN_IF_ERROR(cancel.check());
        auto path = fs.root() / std::filesystem::path(f.path);
        auto time = std::filesystem::last_write_time(path, ec);
        if (ec) continue;
        Stamp stamp{f.size, time};
        auto previous = known_.find(f.path);
        const bool unchanged = previous != known_.end() && previous->second == stamp;
        if (full_scan || !unchanged) changes.push_back({f.path, false, !initialized_ || unchanged});
        current.emplace(f.path, stamp);
    }
    for (const auto& [path, stamp] : known_) {
        if (!current.contains(path)) changes.push_back({path, true});
    }
    known_ = std::move(current);
    initialized_ = true;
    return changes;
}

Status CaptureOptions::validate() const {
    if (poll_interval < 10ms || poll_interval > 24h || debounce < 0ms || debounce > 24h ||
        rescan_interval <= debounce || rescan_interval < poll_interval || rescan_interval > 24h ||
        !max_file_bytes || !max_files_per_poll)
        return {ErrorCode::invalid_argument, "invalid capture intervals or size limits"};
    return {};
}

AutoCapture::AutoCapture(Workspace& ws, CaptureOptions options, std::unique_ptr<IWorkspaceWatcher> watcher)
    : ws_(ws), options_(options), watcher_(std::move(watcher)) {
    if (!watcher_) watcher_ = std::make_unique<PollingWorkspaceWatcher>();
}

AutoCapture::~AutoCapture() {
    request_stop();
    if (worker_.joinable()) worker_.join();
}

void AutoCapture::request_stop() {
    cancel_.cancel();
    std::lock_guard lock(mu_);
    wake_.notify_all();
}

Status AutoCapture::start() {
    std::lock_guard lock(mu_);
    CV_RETURN_IF_ERROR(options_.validate());
    if (ws_.root() == ws_.root().root_path())
        return {ErrorCode::path_outside_workspace, "cannot watch an entire filesystem"};
    CV_RETURN_IF_ERROR(cancel_.check());
    if (worker_.joinable()) return {ErrorCode::invalid_state, "capture already running"};
    try {
        worker_ = std::thread(&AutoCapture::run, this);
    } catch (const std::system_error&) {
        return {ErrorCode::io_error, "cannot start capture worker"};
    }
    status_.running = true;
    return {};
}

void AutoCapture::pause() {
    std::lock_guard lock(mu_);
    status_.paused = true;
    wake_.notify_all();
}

void AutoCapture::resume() {
    std::lock_guard lock(mu_);
    status_.paused = false;
    next_rescan_.reset();
    wake_.notify_all();
}

CaptureStatus AutoCapture::status() const {
    std::lock_guard lock(mu_);
    auto s = status_;
    s.pending = pending_.size();
    return s;
}

void AutoCapture::failed(const Error& error) {
    ++status_.errors;
    status_.last_error = error;
}

Status AutoCapture::poll(Clock::time_point now) {
    std::lock_guard lock(mu_);
    CV_RETURN_IF_ERROR(options_.validate());
    CV_RETURN_IF_ERROR(cancel_.check());
    if (status_.paused) return {};
    const bool rescan = !next_rescan_ || now >= *next_rescan_;
    auto events = watcher_->poll(ws_.watch_fs(), rescan, cancel_);
    if (!events.ok()) {
        if (events.code() != ErrorCode::cancelled) failed(events.error());
        return events.error();
    }
    if (rescan) next_rescan_ = now + options_.rescan_interval;
    for (const auto& event : *events) {
        auto canonical = normalize_relative_path(event.path);
        if (!canonical.ok() || *canonical != event.path || ignored(event.path)) {
            ++status_.skipped;
            continue;
        }
        if (event.refresh_only && pending_.contains(event.path)) continue;
        pending_[event.path] = {now + options_.debounce, event.removed, event.refresh_only};
    }

    // Do not make a new save wait behind a whole project's initial content
    // check. Within each group, preserve the oldest deadlines across rescans.
    std::vector<decltype(pending_)::iterator> ready;
    for (auto it = pending_.begin(); it != pending_.end(); ++it)
        if (it->second.due <= now) ready.push_back(it);
    const auto count = std::min(ready.size(), options_.max_files_per_poll);
    std::partial_sort(ready.begin(), ready.begin() + count, ready.end(), [](auto a, auto b) {
        if (a->second.refresh_only != b->second.refresh_only) return !a->second.refresh_only;
        if (a->second.due != b->second.due) return a->second.due < b->second.due;
        return a->first < b->first;
    });
    ready.resize(count);
    for (auto it : ready) {
        CV_RETURN_IF_ERROR(cancel_.check());
        auto result = ws_.capture_change({it->first, it->second.removed}, options_.max_file_bytes);
        if (!result.ok()) {
            failed(result.error());
            if (result.code() == ErrorCode::io_error) {
                it->second.due = now + options_.poll_interval;
                continue;
            }
        } else if (*result == Workspace::CaptureResult::retry) {
            it->second.due = now + options_.debounce;
            continue;
        } else if (*result == Workspace::CaptureResult::recorded) {
            ++status_.captured;
        } else if (*result == Workspace::CaptureResult::skipped) {
            ++status_.skipped;
        }
        pending_.erase(it);
    }
    return {};
}

void AutoCapture::run() noexcept {
    try {
        while (!cancel_.is_cancelled()) {
            (void)poll(Clock::now());
            std::unique_lock lock(mu_);
            if (status_.paused) {
                wake_.wait(lock, [&] { return cancel_.is_cancelled() || !status_.paused; });
            } else {
                wake_.wait_for(lock, options_.poll_interval, [&] { return cancel_.is_cancelled() || status_.paused; });
            }
        }
    } catch (...) {
        std::lock_guard lock(mu_);
        failed({ErrorCode::internal, "unexpected capture worker failure"});
    }
    std::lock_guard lock(mu_);
    status_.running = false;
}

} // namespace chronovault
