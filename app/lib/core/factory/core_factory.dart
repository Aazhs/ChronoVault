import '../core_service.dart';
import 'core_factory_stub.dart'
    if (dart.library.ffi) 'core_factory_native.dart'
    as impl;

/// Which core implementation the app runs on.
enum CoreBackend {
  /// The real C++ core through Dart FFI (CV-11).
  native,

  /// The in-memory demo core (web preview, missing library, `CV_CORE=mock`).
  mock,
}

/// The created service plus why it was chosen (shown in Settings).
class CoreSelection {
  const CoreSelection(this.service, this.backend, [this.reason]);
  final CoreService service;
  final CoreBackend backend;

  /// Why the mock is used, when it is.
  final String? reason;
}

/// Picks the native core when libchronovault loads, else the mock.
/// `--dart-define=CV_CORE=mock` forces the mock.
CoreSelection createCoreService() {
  const forced = String.fromEnvironment('CV_CORE');
  return impl.createCoreService(forceMock: forced == 'mock');
}
