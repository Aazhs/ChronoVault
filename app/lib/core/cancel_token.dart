import 'dart:async';

import 'contracts/contracts.dart';

/// Dart-side cancellation handle. The real adapter maps it onto
/// `cv_cancel_token` (cancel() -> cv_cancel_token_cancel).
class CancelToken {
  final Completer<void> _completer = Completer<void>();
  bool _cancelled = false;

  bool get isCancelled => _cancelled;

  /// Completes once [cancel] has been called.
  Future<void> get whenCancelled => _completer.future;

  void cancel() {
    if (_cancelled) return;
    _cancelled = true;
    _completer.complete();
  }

  /// Throws `CoreException(cancelled)` if cancelled.
  void throwIfCancelled() {
    if (_cancelled) throw const CoreException(CoreErrorCode.cancelled);
  }
}
