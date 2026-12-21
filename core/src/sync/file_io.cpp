#include "file_io.h"

#include <system_error>

#ifdef _WIN32
#include <io.h>
#else
#include <fcntl.h>
#include <unistd.h>
#endif

namespace chronovault::sync::detail {

namespace fs = std::filesystem;

static bool sync_stream(std::FILE* f) {
    if (std::fflush(f) != 0) return false;
#ifdef _WIN32
    return _commit(_fileno(f)) == 0;
#else
    return ::fsync(::fileno(f)) == 0;
#endif
}

void fsync_dir(const fs::path& dir) {
#ifndef _WIN32
    int fd = ::open(dir.c_str(), O_RDONLY);
    if (fd >= 0) {
        (void)::fsync(fd);
        ::close(fd);
    }
#else
    (void)dir;
#endif
}

Status write_file_atomic(const fs::path& path, std::string_view data, bool durable) {
    fs::path tmp = path;
    tmp += ".tmp";
    std::FILE* f = std::fopen(tmp.string().c_str(), "wb");
    if (!f) return Status(ErrorCode::io_error, "cannot open " + tmp.string());
    bool ok = data.empty() || std::fwrite(data.data(), 1, data.size(), f) == data.size();
    ok = ok && (durable ? sync_stream(f) : std::fflush(f) == 0);
    ok = (std::fclose(f) == 0) && ok;
    if (!ok) {
        std::error_code ec;
        fs::remove(tmp, ec);
        return Status(ErrorCode::io_error, "write failed: " + tmp.string());
    }
    std::error_code ec;
    fs::rename(tmp, path, ec);
    if (ec) {
        fs::remove(tmp, ec);
        return Status(ErrorCode::io_error, "rename failed: " + path.string());
    }
    if (durable) fsync_dir(path.parent_path().empty() ? fs::path(".") : path.parent_path());
    return {};
}

Status AppendFile::open(const fs::path& path) {
    close();
    f_ = std::fopen(path.string().c_str(), "ab");
    if (!f_) return Status(ErrorCode::io_error, "cannot open journal " + path.string());
    return {};
}

Status AppendFile::append(std::string_view data, bool sync) {
    if (!f_) return Status(ErrorCode::invalid_state, "journal not open");
    if (std::fwrite(data.data(), 1, data.size(), f_) != data.size())
        return Status(ErrorCode::io_error, "journal write failed");
    if (sync ? !sync_stream(f_) : std::fflush(f_) != 0)
        return Status(ErrorCode::io_error, "journal flush failed");
    return {};
}

void AppendFile::close() {
    if (f_) {
        std::fclose(f_);
        f_ = nullptr;
    }
}

} // namespace chronovault::sync::detail
