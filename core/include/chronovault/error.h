#pragma once
// ChronoVault error model (CV-01).
//
// Every fallible core API returns `Status` or `Result<T>`. Exceptions never
// cross module or ABI boundaries. Numeric values of `ErrorCode` are part of the
// frozen C ABI (see chronovault_c.h and contracts/error_codes.md) and must
// never be renumbered; only append.

#include <cstdint>
#include <optional>
#include <string>
#include <string_view>
#include <utility>
#include <variant>

namespace chronovault {

enum class ErrorCode : std::int32_t {
    ok = 0,
    invalid_argument = 1,
    not_found = 2,
    already_exists = 3,
    io_error = 4,
    path_outside_workspace = 5,
    integrity_failure = 6,       // hash mismatch, corrupted manifest, bad parent link
    stack_underflow = 7,         // undo/redo with nothing to pop
    invalid_state = 8,           // operation not valid in the current state
    cycle_detected = 9,          // version graph invariant violation
    conflict = 10,               // divergent history (converted into a branch)
    cancelled = 11,
    serialization_error = 12,
    unsupported = 13,
    transport_error = 14,        // sync transport failure (retryable)
    crypto_error = 15,
    internal = 99,
};

/// Stable lowercase identifier, e.g. "stack_underflow". Used in JSON payloads.
std::string_view to_string(ErrorCode code) noexcept;
/// Inverse of to_string. Unknown strings map to ErrorCode::internal.
ErrorCode error_code_from_string(std::string_view name) noexcept;

struct Error {
    ErrorCode code = ErrorCode::internal;
    std::string message;
};

class [[nodiscard]] Status {
public:
    Status() = default;  // ok
    Status(ErrorCode code, std::string message) : error_(Error{code, std::move(message)}) {}
    Status(Error error) : error_(std::move(error)) {}  // NOLINT(google-explicit-constructor)

    static Status ok_status() { return {}; }

    bool ok() const noexcept { return !error_.has_value(); }
    explicit operator bool() const noexcept { return ok(); }
    ErrorCode code() const noexcept { return error_ ? error_->code : ErrorCode::ok; }
    const std::string& message() const& noexcept;
    std::string message() && { return error_ ? std::move(error_->message) : std::string{}; }
    const Error& error() const { return *error_; }

private:
    std::optional<Error> error_;
};

template <typename T>
class [[nodiscard]] Result {
public:
    Result(T value) : data_(std::move(value)) {}            // NOLINT(google-explicit-constructor)
    Result(Error error) : data_(std::move(error)) {}        // NOLINT(google-explicit-constructor)
    Result(ErrorCode code, std::string message) : data_(Error{code, std::move(message)}) {}
    Result(Status status) : data_(status.error()) {}         // NOLINT; status must be an error

    bool ok() const noexcept { return std::holds_alternative<T>(data_); }
    explicit operator bool() const noexcept { return ok(); }

    T& value() & { return std::get<T>(data_); }
    const T& value() const& { return std::get<T>(data_); }
    T value() && { return std::get<T>(std::move(data_)); }  // by value: safe on temporaries
    T* operator->() { return &value(); }
    const T* operator->() const { return &value(); }
    T& operator*() & { return value(); }
    const T& operator*() const& { return value(); }
    T operator*() && { return std::move(*this).value(); }

    const Error& error() const { return std::get<Error>(data_); }
    ErrorCode code() const noexcept { return ok() ? ErrorCode::ok : error().code; }
    Status status() const { return ok() ? Status{} : Status{error()}; }

private:
    std::variant<T, Error> data_;
};

inline Status to_status(const Status& s) { return s; }
template <typename T>
Status to_status(const Result<T>& r) { return r.status(); }

} // namespace chronovault

// Propagate an error from a Status or Result<T> expression. Works in functions
// returning Status or any Result<U> (both are constructible from Error).
#define CV_RETURN_IF_ERROR(expr)                                         \
    do {                                                                 \
        auto _cv_st = ::chronovault::to_status(expr);                    \
        if (!_cv_st.ok()) return _cv_st.error();                         \
    } while (0)
