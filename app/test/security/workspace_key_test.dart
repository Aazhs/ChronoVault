import 'dart:convert';
import 'dart:typed_data';

import 'package:chronovault/cloud/cloud_repository.dart';
import 'package:chronovault/cloud/encrypted_operations.dart';
import 'package:chronovault/cloud/sync_engine.dart';
import 'package:chronovault/core/contracts/contracts.dart';
import 'package:chronovault/core/prefs/secure_store.dart';
import 'package:chronovault/security/workspace_key.dart';
import 'package:flutter_test/flutter_test.dart';

final _cryptoError = isA<CoreException>().having(
  (error) => error.code,
  'code',
  CoreErrorCode.cryptoError,
);

class _BrokenStore extends InMemorySecureStore {
  @override
  Future<void> write(String key, String value) async => throw Exception(value);
}

void main() {
  test('setup persists one key per member and workspace, recovery restores metadata', () async {
    final storage = InMemorySecureStore();
    final store = WorkspaceKeyStore(storage, 'member', 'ws');
    expect(await store.read(), isNull);
    final key = await store.setup();
    final recovery = key.exportRecovery();
    expect((await store.setup()).exportRecovery(), recovery);
    expect(
      (await WorkspaceKeyStore(
        storage,
        'member',
        'ws',
      ).read())!.exportRecovery(),
      recovery,
    );
    expect(await WorkspaceKeyStore(storage, 'other', 'ws').read(), isNull);
    expect(await WorkspaceKeyStore(storage, 'member', 'other').read(), isNull);
    final restored = await WorkspaceKey.recover('ws', ' $recovery\n');
    expect(restored.metadata.id, key.metadata.id);
    expect(restored.metadata.createdAt, key.metadata.createdAt);
    expect(restored.metadata.generation, 1);
    expect(restored.metadata.nextGeneration, 2);
    expect(key.toString(), isNot(contains(recovery)));
    await expectLater(
      store.save(await WorkspaceKey.generate('ws')),
      throwsA(_cryptoError),
    );
    expect((await store.read())!.exportRecovery(), recovery);
  });

  test(
    'wrong workspace, malformed recovery and storage exceptions are sanitized',
    () async {
      final key = await WorkspaceKey.generate('ws');
      final code = key.exportRecovery();
      await expectLater(
        WorkspaceKey.recover('other', code),
        throwsA(_cryptoError),
      );
      for (final input in [
        '',
        '$code!',
        code.replaceFirst('.1.', '.2.'),
        'CV1.1.1.!!!.x',
      ]) {
        await expectLater(
          WorkspaceKey.recover('ws', input),
          throwsA(_cryptoError),
        );
      }
      await expectLater(
        WorkspaceKeyStore(_BrokenStore(), 'me', 'ws').save(key),
        throwsA(
          _cryptoError.having(
            (e) => e.toString(),
            'message',
            isNot(contains(code)),
          ),
        ),
      );
    },
  );

  test('authenticated envelopes bind nonce, header, address and key', () async {
    final key = await WorkspaceKey.generate('ws');
    final a = AeadWorkspaceCipher(key);
    final b = AeadWorkspaceCipher(
      await WorkspaceKey.recover('ws', key.exportRecovery()),
    );
    final wrong = AeadWorkspaceCipher(await WorkspaceKey.generate('ws'));
    final bytes = utf8.encode('private document');
    final hash = sha256Of(bytes);
    final address = a.address(hash);
    expect(blobKey(address), matches(RegExp(r'^[a-f0-9]{64}$')));
    expect(() => blobKey(hash), throwsA(isA<CoreException>()));
    expect(address, isNot(hash.substring(7)));
    expect(address, b.address(hash));
    expect(address, isNot(wrong.address(hash)));
    final encrypted = await a.seal(bytes, address);
    expect(encrypted, isNot(await b.seal(bytes, address)));
    expect(await b.open(encrypted, address), bytes);
    await expectLater(wrong.open(encrypted, address), throwsA(_cryptoError));
    await expectLater(b.open(encrypted, 'other'), throwsA(_cryptoError));
    await expectLater(b.open(bytes, address), throwsA(_cryptoError));
    for (final i in [0, 42, encrypted.length - 1]) {
      final damaged = Uint8List.fromList(encrypted);
      damaged[i] ^= 1;
      await expectLater(b.open(damaged, address), throwsA(_cryptoError));
    }
    final empty = Uint8List(0);
    expect(await b.open(await a.seal(empty, address), address), isEmpty);
  });

  test('CVB1 matches the native snapshot cipher test vector', () async {
    // Public interoperability fixture from test_snapshot_store.cpp.
    const ws = '11111111-2222-4333-8444-555555555555';
    final fixture = base64Url.encode(List.generate(32, (i) => i));
    final key = await WorkspaceKey.recover(
      ws,
      'CV1.1.1.$fixture.a44463b02fbe5197219f2ab5a29d9680',
    );
    expect(key.metadata.id, 'cvb1:1492a4f8814678a4c5a6b5cde6be016c');
    final cipher = AeadWorkspaceCipher(key);
    final bytes = utf8.encode('hello world');
    expect(
      cipher.address(sha256Of(bytes)),
      '694d4796d5968e9d52b590b6991985f6281559c48511d49f94fcbe3adb8c2345',
    );
    final native = base64Decode(
      'Q1ZCMRSSpPiBRnikxaa1zea+AWwAAQIDBAUGBwgJCgsMDQ4PEBESExQVFhd9mqKL'
      'fiSbpry09mVGMuyGq3lIx09ToH6zfMc=',
    );
    expect(await cipher.open(native), bytes);
    final sealed = await cipher.seal(bytes);
    expect(sealed.take(20), native.take(20));
    expect(sealed.length, native.length);
    await expectLater(cipher.open(sealed, 'operation'), throwsA(_cryptoError));
  });

  test('large buffers round trip in the worker isolate', () async {
    final cipher = AeadWorkspaceCipher(await WorkspaceKey.generate('ws'));
    final data = Uint8List(300 * 1024)..last = 123;
    final encrypted = await cipher.seal(data);
    final restored = await cipher.open(encrypted);
    expect(sha256Of(restored), sha256Of(data));
    encrypted.last ^= 1;
    await expectLater(cipher.open(encrypted), throwsA(_cryptoError));
  });

  test(
    'RPC records hide names and hashes and bind public routing fields',
    () async {
      final cipher = AeadWorkspaceCipher(await WorkspaceKey.generate('ws'));
      final codec = EncryptedOperations(cipher);
      final hash = sha256Of(utf8.encode('private'));
      final op = Operation(
        id: 'op',
        workspaceId: 'ws',
        deviceId: 'device',
        kind: OperationKind.rename,
        path: 'secret.txt',
        newPath: 'private.txt',
        beforeHash: hash,
        versionHash: hash,
        versionId: 'version',
        lamport: 1,
        createdAt: DateTime.utc(2026),
        idempotencyKey: 'device:1',
      );
      final wire = await codec.seal(op);
      final json = jsonEncode(wire.toJson());
      for (final secret in [op.path, op.newPath!, hash]) {
        expect(json, isNot(contains(secret)));
      }
      expect(
        await codec.open(Operation.fromJson(jsonDecode(json) as Json)),
        op,
      );
      for (final field in ['device_id', 'version_id', 'before_hash', 'path']) {
        final edited = Operation.fromJson({...wire.toJson(), field: 'changed'});
        await expectLater(codec.open(edited), throwsA(_cryptoError));
      }
      await expectLater(codec.open(op), throwsA(_cryptoError));
    },
  );
}
