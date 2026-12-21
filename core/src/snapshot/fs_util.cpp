#include "fs_util.h"

#include <atomic>
#include <chrono>
#include <cstdio>
#include <fstream>
#include <random>
#include <string>

#if !defined(_WIN32)
#include <fcntl.h>
#include <unistd.h>
#endif

namespace chronovault::detail {

namespace fs = std::filesystem;

namespace {

std::string unique_temp_name() {
    static const std::uint64_t salt = [] {
        std::random_device rd;
        return (static_cast<std::uint64_t>(rd()) << 32) ^ rd();
    }();
    static std::atomic<std::uint64_t> counter{0};
    auto now = std::chrono::steady_clock::now().time_since_epoch().count();
    char buf[64];
    std::snprintf(buf, sizeof buf, "%016llx-%llx",
                  static_cast<unsigned long long>(salt ^ static_cast<std::uint64_t>(now)),
                  static_cast<unsigned long long>(counter.fetch_add(1)));
    return std::string(kTempPrefix) + buf;
}

Status io(const std::string& what, const std::error_code& ec) {
    return Status(ErrorCode::io_error, what + ": " + ec.message());
}

#if !defined(_WIN32)
Status write_fd(const fs::path& p, const std::uint8_t* data, std::size_t n) {
    int fd = ::open(p.c_str(), O_WRONLY | O_CREAT | O_EXCL, 0666);
    if (fd < 0) return Status(ErrorCode::io_error, "cannot create temp file " + p.string());
    std::size_t off = 0;
    while (off < n) {
        ssize_t w = ::write(fd, data + off, n - off);
        if (w < 0) {
            if (errno == EINTR) continue;
            ::close(fd);
            return Status(ErrorCode::io_error, "write failed: " + p.string());
        }
        off += static_cast<std::size_t>(w);
    }
    if (::fsync(fd) != 0) {
        ::close(fd);
        return Status(ErrorCode::io_error, "fsync failed: " + p.string());
    }
    if (::close(fd) != 0) return Status(ErrorCode::io_error, "close failed: " + p.string());
    return {};
}

void sync_dir(const fs::path& dir) {
    int fd = ::open(dir.c_str(), O_RDONLY);
    if (fd < 0) return;
    (void)::fsync(fd);
    ::close(fd);
}
#else
Status write_fd(const fs::path& p, const std::uint8_t* data, std::size_t n) {
    std::ofstream f(p, std::ios::binary | std::ios::trunc);
    if (!f) return Status(ErrorCode::io_error, "cannot create temp file " + p.string());
    f.write(reinterpret_cast<const char*>(data), static_cast<std::streamsize>(n));
    f.flush();
    if (!f) return Status(ErrorCode::io_error, "write failed: " + p.string());
    return {};
}
void sync_dir(const fs::path&) {}
#endif

} // namespace

Status atomic_write_file(const fs::path& target, const std::uint8_t* data, std::size_t n,
                         const fs::path& tmp_dir) {
    std::error_code ec;
    fs::create_directories(target.parent_path(), ec);
    if (ec) return io("cannot create directory " + target.parent_path().string(), ec);
    fs::create_directories(tmp_dir, ec);
    if (ec) return io("cannot create directory " + tmp_dir.string(), ec);

    fs::path tmp = tmp_dir / unique_temp_name();
    Status st = write_fd(tmp, data, n);
    if (!st.ok()) {
        fs::remove(tmp, ec);
        return st;
    }
    fs::rename(tmp, target, ec);
    if (ec) {
        std::error_code ec2;
        fs::remove(tmp, ec2);
        return io("cannot rename into place " + target.string(), ec);
    }
    sync_dir(target.parent_path());
    return {};
}

Status read_whole_file(const fs::path& p, std::vector<std::uint8_t>& out, std::uint64_t max_bytes) {
    std::error_code ec;
    auto size = fs::file_size(p, ec);
    if (ec) return io("cannot stat " + p.string(), ec);
    if (size > max_bytes || size > out.max_size()) return {ErrorCode::unsupported, "file exceeds read limit"};
    std::ifstream f(p, std::ios::binary);
    if (!f) return Status(ErrorCode::io_error, "cannot open " + p.string());
    out.resize(static_cast<std::size_t>(size));
    if (size > 0) {
        f.read(reinterpret_cast<char*>(out.data()), static_cast<std::streamsize>(size));
        if (static_cast<std::uintmax_t>(f.gcount()) != size)
            return Status(ErrorCode::io_error, "short read: " + p.string());
    }
    return {};
}

} // namespace chronovault::detail
