import '../ffi/ffi_core_service.dart';
import '../mock/mock_core_service.dart';
import 'core_factory.dart';

CoreSelection createCoreService({required bool forceMock}) {
  if (forceMock) {
    return CoreSelection(MockCoreService(), CoreBackend.mock, 'CV_CORE=mock');
  }
  // A packaging or ABI failure must never redirect real work into a demo.
  final native = FfiCoreService()..loadBindings();
  return CoreSelection(native, CoreBackend.native);
}
