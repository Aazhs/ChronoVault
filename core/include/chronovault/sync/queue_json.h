#pragma once
// JSON helpers for queue records (contracts "QueuedOperation") and the
// cv_sync_pending payload {"pending":[QueuedOperation...]}.

#include "chronovault/model_json.h"
#include "chronovault/sync/queue.h"

#include <vector>

namespace chronovault::sync {

Json to_json(const QueuedOperation& q);
Result<QueuedOperation> queued_operation_from_json(const Json& j);
/// {"pending":[...]}
Json pending_json(const std::vector<QueuedOperation>& records);

} // namespace chronovault::sync
