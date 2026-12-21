#pragma once
// JSON (de)serialization for model.h using vendored nlohmann/json.
// from_json helpers validate shape and return serialization_error/invalid_argument
// instead of throwing.

#include "chronovault/model.h"

#include <nlohmann/json.hpp>

namespace chronovault {

using Json = nlohmann::json;

Json to_json(const DeltaStats& stats);
Json to_json(const OperationRequest& r);
Json to_json(const Operation& op);
Json to_json(const Version& v);
Json to_json(const Branch& b);

Result<OperationRequest> operation_request_from_json(const Json& j);
Result<Operation> operation_from_json(const Json& j);
Result<Version> version_from_json(const Json& j);
Result<Branch> branch_from_json(const Json& j);

/// Parses text without throwing.
Result<Json> parse_json(std::string_view text);

/// {"error":{"code":"...","message":"..."}}
Json error_json(const Error& e);

} // namespace chronovault
