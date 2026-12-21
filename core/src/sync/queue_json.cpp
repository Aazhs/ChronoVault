#include "chronovault/sync/queue_json.h"

namespace chronovault::sync {

Json to_json(const QueuedOperation& q) {
    Json j{{"operation", to_json(q.operation)}, {"attempts", q.attempts}, {"state", to_string(q.state)}};
    if (q.next_attempt_at > 0) j["next_attempt_at"] = format_time_rfc3339(q.next_attempt_at);
    if (!q.last_error.empty()) j["last_error"] = q.last_error;
    return j;
}

Result<QueuedOperation> queued_operation_from_json(const Json& j) {
    if (!j.is_object()) return Error{ErrorCode::serialization_error, "QueuedOperation must be an object"};
    auto op_it = j.find("operation");
    auto at_it = j.find("attempts");
    auto st_it = j.find("state");
    if (op_it == j.end() || at_it == j.end() || st_it == j.end() || !at_it->is_number_unsigned() ||
        !st_it->is_string())
        return Error{ErrorCode::serialization_error, "QueuedOperation missing/invalid fields"};
    auto op = operation_from_json(*op_it);
    CV_RETURN_IF_ERROR(op);
    auto st = queue_state_from_string(st_it->get<std::string>());
    CV_RETURN_IF_ERROR(st);
    QueuedOperation q;
    q.operation = std::move(*op);
    q.attempts = at_it->get<std::uint32_t>();
    q.state = *st;
    if (auto n = j.find("next_attempt_at"); n != j.end()) {
        if (!n->is_string()) return Error{ErrorCode::serialization_error, "next_attempt_at must be a string"};
        auto t = parse_time_rfc3339(n->get<std::string>());
        CV_RETURN_IF_ERROR(t);
        q.next_attempt_at = *t;
    }
    if (auto e = j.find("last_error"); e != j.end() && e->is_string()) q.last_error = e->get<std::string>();
    return q;
}

Json pending_json(const std::vector<QueuedOperation>& records) {
    Json arr = Json::array();
    for (const auto& r : records) arr.push_back(to_json(r));
    return Json{{"pending", std::move(arr)}};
}

} // namespace chronovault::sync
