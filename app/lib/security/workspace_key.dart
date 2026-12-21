import 'dart:convert';
import 'dart:isolate';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:cryptography/cryptography.dart' as crypto;

import '../core/contracts/contracts.dart';
import '../core/core_service.dart';
import '../core/prefs/secure_store.dart';

const _failure = CoreException(CoreErrorCode.cryptoError);

/// Public metadata only. A new generation requires a new secret and key id.
class KeyMetadata {
  const KeyMetadata(this.id, this.generation, this.createdAt);
  final String id;
  final int generation;
  final DateTime createdAt;
  int get nextGeneration => generation + 1;
}

/// One high-entropy root secret. The recovery string is a bearer credential.
/// Neither the key nor its derived keys have a printable representation.
class WorkspaceKey {
  WorkspaceKey._(
    this.workspaceId,
    this._secret,
    this._material,
    int generation,
    int created,
  ) {
    final id = Digest(_material.sublist(64)).toString();
    metadata = KeyMetadata(
      'cvb1:$id',
      generation,
      DateTime.fromMillisecondsSinceEpoch(created, isUtc: true),
    );
  }

  // CVB1, the native transfer format. The first 32 bytes key the AEAD,
  // the next 32 key the address HMAC, and the last 16 are the public key id.
  static Future<WorkspaceKey> _create(
    String workspaceId,
    Uint8List secret,
    int generation,
    int created,
  ) async {
    final hkdf = crypto.Hkdf(hmac: crypto.Hmac.sha512(), outputLength: 80);
    final material = await hkdf.deriveKey(
      secretKey: crypto.SecretKey(secret),
      nonce: utf8.encode(workspaceId.toLowerCase()),
      info: utf8.encode('ChronoVault/blob/CVB1'),
    );
    return WorkspaceKey._(
      workspaceId,
      secret,
      material.bytes,
      generation,
      created,
    );
  }

  static Future<WorkspaceKey> generate(String workspaceId) {
    final random = Random.secure();
    final bytes = Uint8List.fromList(
      List.generate(32, (_) => random.nextInt(256)),
    );
    return _create(
      workspaceId,
      bytes,
      1,
      DateTime.now().millisecondsSinceEpoch,
    );
  }

  final String workspaceId;
  final Uint8List _secret;
  final List<int> _material;
  late final KeyMetadata metadata;

  Digest _derive(String purpose) => Hmac(
    sha256,
    _secret,
  ).convert(utf8.encode('chronovault/v1/$workspaceId/$purpose'));

  /// The native engine derives its own keys. Wipe the borrowed transfer
  /// buffer on success, cancellation and failure.
  Future<WorkspaceInfo> openEncrypted(
    EncryptedWorkspaceCore core, {
    required String workspaceRoot,
    required String stateDir,
    required String deviceId,
  }) async {
    final copy = Uint8List.fromList(_secret);
    try {
      return await core.openEncrypted(
        workspaceRoot: workspaceRoot,
        stateDir: stateDir,
        deviceId: deviceId,
        workspaceId: workspaceId,
        key: copy,
      );
    } finally {
      copy.fillRange(0, copy.length, 0);
    }
  }

  String exportRecovery() => [
    'CV1',
    metadata.generation,
    metadata.createdAt.millisecondsSinceEpoch,
    base64Url.encode(_secret),
    _derive(
      'id/${metadata.generation}/${metadata.createdAt.millisecondsSinceEpoch}',
    ).toString().substring(0, 32),
  ].join('.');

  /// The checksum covers workspace, generation, timestamp and transcription errors.
  /// Never propagate decoder errors, which may contain the entire input.
  static Future<WorkspaceKey> recover(String workspaceId, String input) async {
    try {
      final code = input.trim();
      if (code.length > 128) throw _failure;
      final fields = code.split('.');
      if (fields.length != 5 || fields[0] != 'CV1') throw _failure;
      final bytes = base64Url.decode(fields[3]);
      final generation = int.parse(fields[1]);
      final created = int.parse(fields[2]);
      if (bytes.length != 32 || generation < 1 || created <= 0) throw _failure;
      final key = await _create(workspaceId, bytes, generation, created);
      if (key.exportRecovery() != code) throw _failure;
      return key;
    } on Object {
      throw _failure;
    }
  }
}

/// Local key slots are isolated by signed-in member and workspace. Production
/// uses FlutterSecureStore. Storage errors must never reveal platform arguments.
class WorkspaceKeyStore {
  const WorkspaceKeyStore(this._store, this.memberId, this.workspaceId);
  final SecureStore _store;
  final String memberId;
  final String workspaceId;
  String get _slot => 'cv.workspace.v1.$memberId.$workspaceId';

  Future<WorkspaceKey?> read() async {
    try {
      final stored = await _store.read(_slot);
      if (stored == null) return null;
      return await WorkspaceKey.recover(workspaceId, stored);
    } on Object {
      throw _failure;
    }
  }

  /// Only called before creating a new cloud workspace. A failed cloud
  /// creation can safely be retried with the key already on this device.
  Future<WorkspaceKey> setup() async {
    final current = await read();
    if (current != null) return current;
    return save(await WorkspaceKey.generate(workspaceId));
  }

  Future<WorkspaceKey> save(WorkspaceKey key) async {
    if (key.workspaceId != workspaceId) throw _failure;
    final previous = await read();
    if (previous != null) {
      if (previous.metadata.id != key.metadata.id) throw _failure;
      return previous;
    }
    try {
      await _store.write(_slot, key.exportRecovery());
      final saved = await read();
      if (saved?.metadata.id != key.metadata.id) throw _failure;
      return saved!;
    } on Object {
      throw _failure;
    }
  }
}

/// Without a context the payload is a CVB1 blob. The caller must also check
/// its plaintext hash against authenticated history. Operation envelopes use
/// a separate key and require the public RPC fields as associated data.
abstract interface class WorkspaceCipher {
  String get workspaceId;
  String address(String contentHash);
  Future<Uint8List> seal(Uint8List plaintext, [String? context]);
  Future<Uint8List> open(Uint8List ciphertext, [String? context]);
}

/// XChaCha20-Poly1305. The first 44 bytes (magic, key id, nonce) are
/// authenticated. The 16-byte tag precedes the ciphertext, as in the core.
class AeadWorkspaceCipher implements WorkspaceCipher {
  AeadWorkspaceCipher(WorkspaceKey key)
    : workspaceId = key.workspaceId,
      _blobKey = crypto.SecretKey(key._material.sublist(0, 32)),
      _operationKey = crypto.SecretKey(key._derive('operation').bytes),
      _naming = Hmac(sha512, key._material.sublist(32, 64)),
      _id = key._material.sublist(64);

  @override
  final String workspaceId;
  final crypto.SecretKey _blobKey;
  final crypto.SecretKey _operationKey;
  final Hmac _naming;
  final List<int> _id;
  final _algorithm = crypto.Xchacha20.poly1305Aead();

  @override
  String address(String contentHash) =>
      _naming.convert(utf8.encode(contentHash)).toString().substring(0, 64);

  List<int> _prefix(String? context) => [
    ...ascii.encode(context == null ? 'CVB1' : 'CVO1'),
    ..._id,
  ];

  List<int> _aad(List<int> header, String? context) => [
    ...header,
    if (context != null) ...utf8.encode(context),
  ];

  @override
  Future<Uint8List> seal(Uint8List plaintext, [String? context]) =>
      plaintext.length < 256 * 1024
      ? _seal(plaintext, context)
      : Isolate.run(() => _seal(plaintext, context));

  Future<Uint8List> _seal(Uint8List plaintext, String? context) async {
    try {
      final nonce = _algorithm.newNonce();
      final header = Uint8List.fromList([..._prefix(context), ...nonce]);
      final box = await _algorithm.encrypt(
        plaintext,
        secretKey: context == null ? _blobKey : _operationKey,
        nonce: nonce,
        aad: _aad(header, context),
      );
      return (BytesBuilder(copy: false)
            ..add(header)
            ..add(box.mac.bytes)
            ..add(box.cipherText))
          .takeBytes();
    } on Object {
      throw _failure;
    }
  }

  @override
  Future<Uint8List> open(Uint8List ciphertext, [String? context]) =>
      ciphertext.length < 256 * 1024
      ? _open(ciphertext, context)
      : Isolate.run(() => _open(ciphertext, context));

  Future<Uint8List> _open(Uint8List ciphertext, String? context) async {
    try {
      if (ciphertext.length < 60) throw _failure;
      final prefix = _prefix(context);
      for (var i = 0; i < prefix.length; i++) {
        if (ciphertext[i] != prefix[i]) throw _failure;
      }
      final box = crypto.SecretBox(
        Uint8List.sublistView(ciphertext, 60),
        nonce: Uint8List.sublistView(ciphertext, 20, 44),
        mac: crypto.Mac(Uint8List.sublistView(ciphertext, 44, 60)),
      );
      return Uint8List.fromList(
        await _algorithm.decrypt(
          box,
          secretKey: context == null ? _blobKey : _operationKey,
          aad: _aad(Uint8List.sublistView(ciphertext, 0, 44), context),
        ),
      );
    } on Object {
      throw _failure;
    }
  }
}
