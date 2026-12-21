#include "chronovault/error.h"

#include <array>

namespace chronovault {

namespace {
struct Entry {
    ErrorCode code;
    std::string_view name;
};
constexpr std::array<Entry, 17> kNames{{
    {ErrorCode::ok, "ok"},
    {ErrorCode::invalid_argument, "invalid_argument"},
    {ErrorCode::not_found, "not_found"},
    {ErrorCode::already_exists, "already_exists"},
    {ErrorCode::io_error, "io_error"},
    {ErrorCode::path_outside_workspace, "path_outside_workspace"},
    {ErrorCode::integrity_failure, "integrity_failure"},
    {ErrorCode::stack_underflow, "stack_underflow"},
    {ErrorCode::invalid_state, "invalid_state"},
    {ErrorCode::cycle_detected, "cycle_detected"},
    {ErrorCode::conflict, "conflict"},
    {ErrorCode::cancelled, "cancelled"},
    {ErrorCode::serialization_error, "serialization_error"},
    {ErrorCode::unsupported, "unsupported"},
    {ErrorCode::transport_error, "transport_error"},
    {ErrorCode::crypto_error, "crypto_error"},
    {ErrorCode::internal, "internal"},
}};
const std::string kEmpty;
} // namespace

std::string_view to_string(ErrorCode code) noexcept {
    for (const auto& e : kNames)
        if (e.code == code) return e.name;
    return "internal";
}

ErrorCode error_code_from_string(std::string_view name) noexcept {
    for (const auto& e : kNames)
        if (e.name == name) return e.code;
    return ErrorCode::internal;
}

const std::string& Status::message() const& noexcept {
    return error_ ? error_->message : kEmpty;
}

} // namespace chronovault
