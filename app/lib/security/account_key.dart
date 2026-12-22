import 'dart:convert';

import 'package:cryptography/cryptography.dart';
import 'package:flutter/foundation.dart';

import 'workspace_key.dart';

/// Session-only key for new account workspaces. Password resets and restored
/// sessions without a password use a device copy or the original CV1 code.
/// Supabase Auth receives the login password, so this trusts the auth service.
class AccountKey {
  AccountKey._(this.member, this._key);
  final String member;
  final SecretKey _key;
  static final _cipher = Xchacha20.poly1305Aead();

  static Future<AccountKey> derive(String member, String password) async {
    final bytes = await compute(_derive, (member, password));
    return AccountKey._(member, SecretKey(bytes));
  }

  static Future<List<int>> _derive((String, String) input) async {
    final key =
        await Argon2id(
          parallelism: 1,
          memory: 19456,
          iterations: 2,
          hashLength: 32,
        ).deriveKey(
          secretKey: SecretKey(utf8.encode(input.$2)),
          nonce: utf8.encode('ChronoVault/account/v1/${input.$1}'),
        );
    return key.extractBytes();
  }

  // Fake auth runs in widget tests without worker isolates.
  static Future<AccountKey> fake(String member, String password) async =>
      AccountKey._(
        member,
        SecretKey((await Sha256().hash(utf8.encode(password))).bytes),
      );

  List<int> _context(String workspace) =>
      utf8.encode('ChronoVault/wrap/v1/$member/$workspace');

  Future<String> wrap(WorkspaceKey key) async {
    final box = await _cipher.encrypt(
      utf8.encode(key.exportRecovery()),
      secretKey: _key,
      aad: _context(key.workspaceId),
    );
    return 'CVW1.${base64Url.encode(box.concatenation())}';
  }

  Future<String?> unwrap(String workspace, String envelope) async {
    if (!envelope.startsWith('CVW1.') || envelope.length > 256) return null;
    try {
      final box = SecretBox.fromConcatenation(
        base64Url.decode(envelope.substring(5)),
        nonceLength: 24,
        macLength: 16,
      );
      final bytes = await _cipher.decrypt(
        box,
        secretKey: _key,
        aad: _context(workspace),
      );
      return utf8.decode(bytes);
    } on Object {
      // No decoder errors or ciphertext in application logs.
      return null;
    }
  }
}
