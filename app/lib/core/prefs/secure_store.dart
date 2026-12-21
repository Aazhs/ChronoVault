import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:uuid/uuid.dart';

/// Well-known secure-storage keys.
class SecureKeys {
  const SecureKeys._();
  static const deviceId = 'device_id';
  static const accessToken = 'auth_access_token';
  static const refreshToken = 'auth_refresh_token';
}

/// Key/value store backed by platform secure storage (Keychain, Keystore,
/// Windows Credential Locker). Holds device id, tokens and workspace keys.
abstract class SecureStore {
  Future<String?> read(String key);
  Future<void> write(String key, String value);
  Future<void> delete(String key);
}

class FlutterSecureStore implements SecureStore {
  const FlutterSecureStore([
    this._storage = const FlutterSecureStorage(
      aOptions: AndroidOptions(resetOnError: false),
      iOptions: IOSOptions(
        accessibility: KeychainAccessibility.unlocked_this_device,
      ),
      // No shared access group or provisioning profile is required.
      mOptions: MacOsOptions(usesDataProtectionKeychain: false),
    ),
  ]);

  final FlutterSecureStorage _storage;

  @override
  Future<String?> read(String key) => _storage.read(key: key);

  @override
  Future<void> write(String key, String value) =>
      _storage.write(key: key, value: value);

  @override
  Future<void> delete(String key) => _storage.delete(key: key);
}

class InMemorySecureStore implements SecureStore {
  final Map<String, String> _data = {};

  @override
  Future<String?> read(String key) async => _data[key];

  @override
  Future<void> write(String key, String value) async => _data[key] = value;

  @override
  Future<void> delete(String key) async => _data.remove(key);
}

/// Returns the persisted device UUID, generating and storing one on first use.
Future<String> loadOrCreateDeviceId(SecureStore store) async {
  final existing = await store.read(SecureKeys.deviceId);
  if (existing != null && existing.isNotEmpty) return existing;
  final id = const Uuid().v4();
  await store.write(SecureKeys.deviceId, id);
  return id;
}
