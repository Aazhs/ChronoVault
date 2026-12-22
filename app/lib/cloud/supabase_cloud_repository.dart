import 'dart:async';
import 'dart:io' show SocketException;
import 'dart:typed_data';

import 'package:supabase_flutter/supabase_flutter.dart';

import '../core/contracts/contracts.dart';
import '../security/account_key.dart';
import 'cloud_models.dart';
import 'cloud_repository.dart';

const _bucket = 'snapshots';

/// [CloudRepository] on Supabase (CV-10). Uses only the anon key plus the
/// user's session; RLS and the RPCs from `supabase/migrations` enforce every
/// rule server-side.
class SupabaseCloudRepository implements CloudRepository {
  SupabaseCloudRepository(this.client);

  final SupabaseClient client;

  @override
  bool get isConfigured => true;

  @override
  CloudUser? get currentUser => _toUser(client.auth.currentUser);

  @override
  Stream<CloudUser?> get userChanges => client.auth.onAuthStateChange.map((s) {
    if (s.session == null || s.event == AuthChangeEvent.passwordRecovery) {
      _accountKey = null;
    }
    return _toUser(s.session?.user);
  });

  static CloudUser? _toUser(User? u) =>
      u == null ? null : CloudUser(id: u.id, email: u.email);

  Future<T> _guard<T>(Future<T> Function() body) async {
    try {
      return await body();
    } on AuthException catch (e) {
      throw CloudException(e.message, code: e.statusCode);
    } on PostgrestException catch (e) {
      throw CloudException(e.message, code: e.code);
    } on StorageException catch (e) {
      throw CloudException(e.message, code: e.statusCode);
    } on FunctionException catch (e) {
      throw CloudException(
        '${e.details ?? e.reasonPhrase ?? 'Function failed'}',
        code: '${e.status}',
      );
    } on SocketException catch (e) {
      throw CloudException(e.message, offline: true);
    } on TimeoutException {
      throw const CloudException('The server took too long', offline: true);
    } on CloudException {
      rethrow;
    } on Exception catch (e) {
      final text = '$e';
      final offline =
          text.contains('SocketException') ||
          text.contains('Failed host lookup') ||
          text.contains('ClientException') ||
          text.contains('Connection');
      throw CloudException(text, offline: offline);
    }
  }

  @override
  Future<CloudUser> signIn({required String email, required String password}) =>
      _guard(() async {
        final r = await client.auth.signInWithPassword(
          email: email.trim(),
          password: password,
        );
        final user = _toUser(r.user)!;
        _accountKey = _deriveAccountKey(user.id, password);
        return user;
      });

  @override
  Future<CloudUser?> signUp({
    required String email,
    required String password,
    String? emailRedirectTo,
  }) => _guard(() async {
    final r = await client.auth.signUp(
      email: email.trim(),
      password: password,
      emailRedirectTo: emailRedirectTo,
    );
    // Keep the derived key until an in-process email confirmation callback.
    // accountKey requires an authenticated session with this same user ID.
    final user = _toUser(r.user);
    if (user != null) _accountKey = _deriveAccountKey(user.id, password);
    return r.session == null ? null : user;
  });

  @override
  Future<void> signOut() {
    _accountKey = null;
    return _guard(() => client.auth.signOut());
  }

  Future<AccountKey?>? _accountKey;

  Future<AccountKey?> _deriveAccountKey(String member, String password) async {
    try {
      return await AccountKey.derive(member, password);
    } on Object {
      // Keep local and manual recovery available even if the KDF failed.
      return null;
    }
  }

  @override
  Future<AccountKey?> get accountKey async {
    final key = await _accountKey;
    return key?.member == currentUser?.id ? key : null;
  }

  @override
  Future<void> createAccountWorkspace(
    String member,
    String id,
    String envelope, {
    String? folderName,
  }) => _guard(() async {
    await client.rpc(
      folderName == null
          ? 'create_account_workspace'
          : 'create_folder_workspace',
      params: {
        'member': member,
        'ws': id,
        'wrapped_key': envelope,
        'folder_name': ?folderName,
      },
    );
  });

  @override
  Future<String?> accountEnvelope(String member, String workspace) =>
      _guard(() async {
        final row = await client
            .from('account_workspace_keys')
            .select('envelope')
            .eq('user_id', member)
            .eq('workspace_id', workspace)
            .maybeSingle();
        return row?['envelope'] as String?;
      });

  @override
  Future<void> registerDevice({
    required String deviceId,
    required String name,
    required String platform,
  }) => _guard(() async {
    final user = client.auth.currentUser;
    if (user == null) throw const CloudException('Not signed in');
    final existing = await client
        .from('devices')
        .select('id')
        .eq('id', deviceId)
        .maybeSingle();
    final now = DateTime.now().toUtc().toIso8601String();
    if (existing == null) {
      await client.from('devices').insert({
        'id': deviceId,
        'user_id': user.id,
        'name': name,
        'platform': platform,
        'last_seen_at': now,
      });
    } else {
      await client
          .from('devices')
          .update({'name': name, 'platform': platform, 'last_seen_at': now})
          .eq('id', deviceId);
    }
  });

  @override
  Future<List<CloudWorkspace>> listWorkspaces() => _guard(() async {
    final user = client.auth.currentUser;
    if (user == null) throw const CloudException('Not signed in');
    final rows = await client
        .from('workspace_members')
        .select('role, workspaces(id, name, created_at)')
        .eq('user_id', user.id);
    return [
      for (final r in rows)
        if (r['workspaces'] != null)
          CloudWorkspace(
            id: r['workspaces']['id'] as String,
            name: r['workspaces']['name'] as String,
            role: r['role'] as String,
            createdAt: DateTime.tryParse(
              r['workspaces']['created_at'] as String? ?? '',
            ),
          ),
    ]..sort((a, b) => a.name.compareTo(b.name));
  });

  @override
  Future<CloudWorkspace> createWorkspace({
    required String id,
    required String name,
  }) => _guard(() async {
    final user = client.auth.currentUser;
    if (user == null) throw const CloudException('Not signed in');
    await client.from('workspaces').insert({
      'id': id,
      'name': name,
      'created_by': user.id,
    });
    return CloudWorkspace(id: id, name: name, role: 'owner');
  });

  @override
  Future<List<CloudMember>> listMembers(String workspaceId) => _guard(() async {
    final rows = await client.rpc(
      'workspace_member_list',
      params: {'ws': workspaceId},
    );
    return [for (final r in rows as List) CloudMember.fromJson(r as Json)];
  });

  @override
  Future<void> inviteMember(String workspaceId, String email, String role) =>
      _guard(() async {
        await client.rpc(
          'invite_member',
          params: {
            'ws': workspaceId,
            'invitee_email': email,
            'member_role': role,
          },
        );
      });

  @override
  Future<List<PushItemResult>> pushOperations(List<Operation> ops) =>
      _guard(() async {
        final r = await client.rpc(
          'push_operations',
          params: {
            'ops': [for (final o in ops) o.toJson()],
          },
        );
        return [
          for (final item in (r as Json)['results'] as List)
            PushItemResult.fromJson(item as Json),
        ];
      });

  @override
  Future<PullPage> pullOperations(
    String workspaceId, {
    required int sinceSeq,
    int limit = 500,
  }) => _guard(() async {
    final r = await client.rpc(
      'pull_operations_by_seq',
      params: {'ws': workspaceId, 'since_seq': sinceSeq, 'limit': limit},
    ) as Json;
    return PullPage(
      operations: [
        for (final o in r['operations'] as List) Operation.fromJson(o as Json),
      ],
      hasMore: r['has_more'] as bool,
      nextSinceSeq: (r['next_since_seq'] as num).toInt(),
    );
  });

  @override
  Stream<void> remoteChanges(String workspaceId) {
    late final RealtimeChannel channel;
    final controller = StreamController<void>.broadcast();
    controller.onListen = () {
      channel = client
          .channel('cv-ops-$workspaceId')
          .onPostgresChanges(
            event: PostgresChangeEvent.insert,
            schema: 'public',
            table: 'operations',
            filter: PostgresChangeFilter(
              type: PostgresChangeFilterType.eq,
              column: 'workspace_id',
              value: workspaceId,
            ),
            callback: (_) => controller.add(null),
          )
          .subscribe((status, _) {
            // Inserts between the initial pull and channel join (or during
            // a disconnect) are not replayed by Supabase.
            if (status == RealtimeSubscribeStatus.subscribed) {
              controller.add(null);
            }
          });
    };
    controller.onCancel = () async {
      await client.removeChannel(channel);
    };
    return controller.stream;
  }

  String _path(String ws, String hash) => '$ws/${blobKey(hash)}';

  @override
  Future<bool> hasBlob(String workspaceId, String address) => _guard(() async {
    final list = await client.storage
        .from(_bucket)
        .list(
          path: workspaceId,
          searchOptions: SearchOptions(search: blobKey(address), limit: 1),
        );
    return list.any((f) => f.name == blobKey(address));
  });

  @override
  Future<bool> uploadBlob(
    String workspaceId,
    String address,
    Uint8List ciphertext,
  ) => _guard(() async {
    try {
      await client.storage
          .from(_bucket)
          .uploadBinary(
            _path(workspaceId, address),
            ciphertext,
            fileOptions: const FileOptions(
              upsert: false,
              contentType: 'application/octet-stream',
            ),
          );
      return true;
    } on StorageException catch (e) {
      // Content-addressed: an existing object already holds these bytes.
      if (e.statusCode == '409' || e.message.contains('exists')) return false;
      rethrow;
    }
  });

  @override
  Future<Uint8List?> downloadBlob(String workspaceId, String address) =>
      _guard(() async {
        try {
          return await client.storage
              .from(_bucket)
              .download(_path(workspaceId, address));
        } on StorageException catch (e) {
          if (e.statusCode == '404' || e.statusCode == '400') return null;
          rethrow;
        }
      });

  @override
  Future<Json> requestReview(Json request) => _guard(() async {
    final r = await client.functions.invoke('review-version', body: request);
    final data = r.data;
    if (data is Map<String, dynamic>) return data;
    throw const CloudException('Unexpected review response');
  });
}
