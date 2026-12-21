import 'json_util.dart';

/// Mirrors contracts/error_codes.md and the C ABI `CV_ERR_*` constants.
/// Numeric values are frozen; never renumber, only append.
enum CoreErrorCode {
  ok(0, 'ok', 'Done.', retryable: false),
  invalidArgument(
    1,
    'invalid_argument',
    'That input is not valid. Please check it and try again.',
    retryable: false,
  ),
  notFound(2, 'not_found', 'That item no longer exists.', retryable: false),
  alreadyExists(
    3,
    'already_exists',
    'Something with that name already exists. Choose another name.',
    retryable: false,
  ),
  ioError(
    4,
    'io_error',
    "Couldn't access the file. Check permissions and try again.",
    retryable: true,
  ),
  pathOutsideWorkspace(
    5,
    'path_outside_workspace',
    'ChronoVault only works inside your selected workspace folder.',
    retryable: false,
  ),
  integrityFailure(
    6,
    'integrity_failure',
    'Stored history failed an integrity check. Open the recovery center.',
    retryable: false,
  ),
  stackUnderflow(
    7,
    'stack_underflow',
    'There is nothing to undo or redo.',
    retryable: false,
  ),
  invalidState(
    8,
    'invalid_state',
    'That action is not available right now. Refresh and try again.',
    retryable: false,
  ),
  cycleDetected(
    9,
    'cycle_detected',
    'Version history is inconsistent. Please report this problem.',
    retryable: false,
  ),
  conflict(
    10,
    'conflict',
    'Changes diverged and were saved as a separate branch.',
    retryable: false,
  ),
  cancelled(11, 'cancelled', 'Cancelled.', retryable: false),
  serializationError(
    12,
    'serialization_error',
    'Data could not be read. Please report this problem.',
    retryable: false,
  ),
  unsupported(
    13,
    'unsupported',
    'This feature is not available on this device.',
    retryable: false,
  ),
  transportError(
    14,
    'transport_error',
    "Couldn't reach the server. Changes will sync when you're back online.",
    retryable: true,
  ),
  cryptoError(
    15,
    'crypto_error',
    'Encryption or decryption failed. Your data was not changed.',
    retryable: false,
  ),
  internal(
    99,
    'internal',
    'Something went wrong. Please try again.',
    retryable: false,
  );

  const CoreErrorCode(
    this.code,
    this.wireName,
    this.userMessage, {
    required this.retryable,
  });

  /// C ABI status value (`cv_status`).
  final int code;

  /// `ErrorResponse.error.code` string.
  final String wireName;

  /// Default user-facing message (English; see docs/app.md for localization).
  final String userMessage;
  final bool retryable;

  /// Unknown numeric codes map to [internal] (forward compatibility).
  static CoreErrorCode fromCode(int code) => values.firstWhere(
    (c) => c.code == code,
    orElse: () => CoreErrorCode.internal,
  );

  static CoreErrorCode fromWire(String name) => values.firstWhere(
    (c) => c.wireName == name,
    orElse: () => CoreErrorCode.internal,
  );

  /// Cancellation is user-initiated and should not surface as an error.
  bool get isSilent => this == CoreErrorCode.cancelled;
}

/// Thrown by every [CoreService] method on failure.
class CoreException implements Exception {
  const CoreException(this.code, [String? message]) : _message = message;

  /// Parses `{"error":{"code":"stack_underflow","message":"..."}}`.
  factory CoreException.fromJson(Json json) {
    final error = requireField<Json>(json, 'error');
    return CoreException(
      CoreErrorCode.fromWire(requireField<String>(error, 'code')),
      optionalField<String>(error, 'message'),
    );
  }

  factory CoreException.fromStatus(int status, [String? message]) =>
      CoreException(CoreErrorCode.fromCode(status), message);

  final CoreErrorCode code;
  final String? _message;

  /// Technical message from the core (English, for logs).
  String get message => _message ?? code.userMessage;

  /// Message suitable for showing to the user.
  String get userMessage => code.userMessage;

  bool get isCancelled => code == CoreErrorCode.cancelled;

  Json toJson() => {
    'error': {'code': code.wireName, 'message': message},
  };

  @override
  String toString() => 'CoreException(${code.wireName}: $message)';
}
