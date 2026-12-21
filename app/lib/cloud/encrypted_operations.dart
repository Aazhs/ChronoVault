import 'dart:convert';

import '../core/contracts/contracts.dart';
import '../security/workspace_key.dart';

/// Preserve the RPC's routing fields, idempotency and graph. The path column
/// carries a path-safe encrypted envelope for private fields. Hash columns
/// carry only keyed references, including the CV-14 chain hash.
class EncryptedOperations {
  const EncryptedOperations(this.cipher);
  final WorkspaceCipher cipher;

  static const _private = [
    'path',
    'new_path',
    'before_hash',
    'after_hash',
    'version_hash',
  ];
  static const _failure = CoreException(CoreErrorCode.cryptoError);

  String _context(Operation op) {
    if (op.workspaceId != cipher.workspaceId) throw _failure;
    final public = op.toJson()..remove('path');
    // Supabase's pull RPC uses millisecond precision.
    public['created_at'] = op.createdAt.millisecondsSinceEpoch;
    return 'operation/${jsonEncode(public)}';
  }

  Future<Operation> seal(Operation op) async {
    final wire = op.toJson();
    final private = {for (final k in _private) k: wire[k]};
    for (final field in ['before_hash', 'after_hash', 'version_hash']) {
      final hash = wire[field] as String?;
      if (hash != null) wire[field] = 'sha256:${cipher.address(hash)}';
    }
    if (op.newPath != null) wire['new_path'] = 'cv1-target';
    final data = await cipher.seal(
      utf8.encode(jsonEncode(private)),
      _context(Operation.fromJson(wire)),
    );
    final path = 'cv1/${base64Url.encode(data)}';
    if (path.length > 4096) {
      throw const CoreException(CoreErrorCode.invalidArgument);
    }
    wire['path'] = path;
    return Operation.fromJson(wire);
  }

  Future<Operation> open(Operation wire) async {
    try {
      if (!wire.path.startsWith('cv1/') || wire.path.length > 4096) {
        throw _failure;
      }
      final bytes = await cipher.open(
        base64Url.decode(wire.path.substring(4)),
        _context(wire),
      );
      final private = jsonDecode(utf8.decode(bytes)) as Json;
      return Operation.fromJson({
        ...wire.toJson(),
        for (final field in _private) field: private[field],
      });
    } on Object {
      throw _failure;
    }
  }
}
