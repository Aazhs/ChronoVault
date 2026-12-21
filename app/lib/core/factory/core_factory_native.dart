import '../ffi/ffi_core_service.dart';
import '../mock/mock_core_service.dart';
import 'core_factory.dart';

CoreSelection createCoreService({required bool forceMock}) {
  if (forceMock) {
    return CoreSelection(MockCoreService(), CoreBackend.mock, 'CV_CORE=mock');
  }
  final native = FfiCoreService();
  try {
    native.loadBindings();
    return CoreSelection(native, CoreBackend.native);
  } on Object catch (e) {
    return CoreSelection(MockCoreService(), CoreBackend.mock, '$e');
  }
}
