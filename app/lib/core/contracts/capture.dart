import 'json_util.dart';

/// Native watcher budgets. File selection and ignore rules stay in the core.
class CaptureOptions with JsonEquatable {
  const CaptureOptions({
    this.pollIntervalMs = 1000,
    this.debounceMs = 500,
    this.rescanIntervalMs = 60000,
    this.maxFileBytes = 32 * 1024 * 1024,
    this.maxFilesPerPoll = 64,
  });

  static const mobile = CaptureOptions(
    pollIntervalMs: 3000,
    debounceMs: 1000,
    rescanIntervalMs: 120000,
    maxFileBytes: 8 * 1024 * 1024,
    maxFilesPerPoll: 16,
  );

  final int pollIntervalMs;
  final int debounceMs;
  final int rescanIntervalMs;
  final int maxFileBytes;
  final int maxFilesPerPoll;

  @override
  Json toJson() => {
    'poll_interval_ms': pollIntervalMs,
    'debounce_ms': debounceMs,
    'rescan_interval_ms': rescanIntervalMs,
    'max_file_bytes': maxFileBytes,
    'max_files_per_poll': maxFilesPerPoll,
  };
}

class CaptureStatus with JsonEquatable {
  const CaptureStatus({
    this.running = false,
    this.paused = false,
    this.pending = 0,
    this.captured = 0,
    this.skipped = 0,
    this.errors = 0,
    this.lastErrorCode,
  });

  factory CaptureStatus.fromJson(Json json) => CaptureStatus(
    running: requireField<bool>(json, 'running'),
    paused: requireField<bool>(json, 'paused'),
    pending: requireField<int>(json, 'pending'),
    captured: requireField<int>(json, 'captured'),
    skipped: requireField<int>(json, 'skipped'),
    errors: requireField<int>(json, 'errors'),
    lastErrorCode: optionalField<Json>(json, 'last_error')?['code'] as String?,
  );

  final bool running;
  final bool paused;
  final int pending;
  final int captured;
  final int skipped;
  final int errors;
  final String? lastErrorCode;

  @override
  Json toJson() => {
    'running': running,
    'paused': paused,
    'pending': pending,
    'captured': captured,
    'skipped': skipped,
    'errors': errors,
    if (lastErrorCode != null) 'last_error': {'code': lastErrorCode},
  };
}
