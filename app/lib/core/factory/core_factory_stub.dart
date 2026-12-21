import '../mock/mock_core_service.dart';
import 'core_factory.dart';

CoreSelection createCoreService({required bool forceMock}) => CoreSelection(
  MockCoreService(),
  CoreBackend.mock,
  'Native core is not available on this platform',
);
