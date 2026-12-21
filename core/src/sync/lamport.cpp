#include "chronovault/sync/lamport.h"

#include "chronovault/log.h"
#include "file_io.h"

#include <algorithm>
#include <fstream>
#include <sstream>

namespace chronovault::sync {

Result<std::shared_ptr<LamportClock>> LamportClock::open(const std::filesystem::path& file) {
    std::uint64_t v = 0;
    std::error_code ec;
    if (std::filesystem::exists(file, ec)) {
        std::ifstream in(file);
        std::string text;
        std::getline(in, text);
        try {
            std::size_t used = 0;
            v = std::stoull(text, &used);
            if (used != text.size()) throw std::invalid_argument("trailing");
        } catch (...) {
            return Error{ErrorCode::serialization_error, "corrupt lamport file " + file.string()};
        }
    } else if (file.has_parent_path()) {
        std::filesystem::create_directories(file.parent_path(), ec);
    }
    auto clock = std::make_shared<LamportClock>(v);
    clock->file_ = file;
    return clock;
}

std::uint64_t LamportClock::value() const {
    std::lock_guard lk(mu_);
    return value_;
}

std::uint64_t LamportClock::tick() {
    std::lock_guard lk(mu_);
    ++value_;
    persist_locked();
    return value_;
}

std::uint64_t LamportClock::observe(std::uint64_t remote) {
    std::lock_guard lk(mu_);
    value_ = std::max(value_, remote) + 1;
    persist_locked();
    return value_;
}

void LamportClock::persist_locked() {
    if (!file_) return;
    auto st = detail::write_file_atomic(*file_, std::to_string(value_) + "\n", false);
    if (!st.ok()) log::warn("sync.lamport", "persist failed: " + st.message());
}

} // namespace chronovault::sync
