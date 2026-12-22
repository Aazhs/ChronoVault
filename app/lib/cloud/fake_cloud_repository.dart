import 'dart:async';
import 'dart:typed_data';

import 'package:uuid/uuid.dart';

import '../core/contracts/contracts.dart';
import '../security/account_key.dart';
import 'cloud_models.dart';
import 'cloud_repository.dart';

/// In-memory stand-in for the Supabase backend, shared by several
/// [FakeCloudRepository] clients (one per simulated device/user). Mirrors the
/// server contract: idempotent push by id + key, insert-ordered `server_seq`,
/// membership checks, content-addressed blobs.
class FakeCloudServer {
  final Map<String, String> passwords = {}; // email -> password
  final Map<String, String> userIds = {}; // email -> id
  final Map<(String, String), String> envelopes = {};
  final Map<String, DateTime> created = {};
  final Map<String, String> workspaceNames = {};
  final Map<String, Map<String, String>> members = {}; // ws -> user -> role
  final Map<String, String> deviceOwners = {}; // device -> user
  final List<(int, Operation)> operations = [];
  final Map<String, Uint8List> blobs = {};
  final Map<String, Json> reviews = {};
  final StreamController<String> _changes = StreamController.broadcast();
  int _seq = 0;

  /// Set to simulate a network outage.
  bool offline = false;

  void _check() {
    if (offline) {
      throw const CloudException('Network unreachable', offline: true);
    }
  }

  String? role(String ws, String? user) =>
      user == null ? null : members[ws]?[user];
}

class FakeCloudRepository implements CloudRepository {
  FakeCloudRepository(this.server);

  final FakeCloudServer server;
  final StreamController<CloudUser?> _users = StreamController.broadcast();
  CloudUser? _user;

  @override
  bool get isConfigured => true;

  @override
  CloudUser? get currentUser => _user;

  @override
  Stream<CloudUser?> get userChanges => _users.stream;

  String _requireUser() {
    final u = _user;
    if (u == null) throw const CloudException('Not signed in');
    return u.id;
  }

  @override
  Future<CloudUser> signIn({
    required String email,
    required String password,
  }) async {
    server._check();
    if (server.passwords[email] != password) {
      throw const CloudException('Invalid login credentials');
    }
    _user = CloudUser(id: server.userIds[email]!, email: email);
    _accountKey = await AccountKey.fake(_user!.id, password);
    _users.add(_user);
    return _user!;
  }

  @override
  Future<CloudUser?> signUp({
    required String email,
    required String password,
    String? emailRedirectTo,
  }) async {
    server._check();
    if (server.passwords.containsKey(email)) {
      throw const CloudException('User already registered');
    }
    server.passwords[email] = password;
    server.userIds[email] = const Uuid().v4();
    return signIn(email: email, password: password);
  }

  @override
  Future<void> signOut() async {
    _accountKey = null;
    _user = null;
    _users.add(null);
  }

  AccountKey? _accountKey;
  @override
  Future<AccountKey?> get accountKey async => _accountKey;

  @override
  Future<void> createAccountWorkspace(
    String member,
    String id,
    String envelope, {
    String? folderName,
  }) async {
    server._check();
    if (_requireUser() != member ||
        (folderName == null &&
            server.members.values.any((m) => m[member] == 'owner'))) {
      throw const CloudException(
        'Account changed or already connected. Try again.',
      );
    }
    await createWorkspace(id: id, name: folderName ?? 'My workspace');
    server.envelopes[(member, id)] = envelope;
  }

  @override
  Future<String?> accountEnvelope(String member, String workspace) async {
    server._check();
    if (_requireUser() != member || server.role(workspace, member) == null) {
      throw const CloudException('Workspace access unavailable.');
    }
    return server.envelopes[(member, workspace)];
  }

  @override
  Future<void> registerDevice({
    required String deviceId,
    required String name,
    required String platform,
  }) async {
    server._check();
    final user = _requireUser();
    final owner = server.deviceOwners[deviceId];
    if (owner != null && owner != user) {
      throw const CloudException('Device belongs to another user');
    }
    server.deviceOwners[deviceId] = user;
  }

  @override
  Future<List<CloudWorkspace>> listWorkspaces() async {
    server._check();
    final user = _requireUser();
    return [
      for (final e in server.members.entries)
        if (e.value.containsKey(user))
          CloudWorkspace(
            id: e.key,
            name: server.workspaceNames[e.key] ?? e.key,
            role: e.value[user]!,
            createdAt: server.created[e.key],
          ),
    ];
  }

  @override
  Future<CloudWorkspace> createWorkspace({
    required String id,
    required String name,
  }) async {
    server._check();
    final user = _requireUser();
    if (server.workspaceNames.containsKey(id)) {
      throw const CloudException('Workspace already exists', code: '23505');
    }
    server.created[id] = DateTime.now().toUtc();
    server.workspaceNames[id] = name;
    server.members[id] = {user: 'owner'};
    return CloudWorkspace(id: id, name: name, role: 'owner');
  }

  @override
  Future<List<CloudMember>> listMembers(String workspaceId) async {
    server._check();
    final user = _requireUser();
    if (server.role(workspaceId, user) == null) {
      throw const CloudException('Not a member');
    }
    final emails = {for (final e in server.userIds.entries) e.value: e.key};
    return [
      for (final m in server.members[workspaceId]!.entries)
        CloudMember(
          userId: m.key,
          role: m.value,
          email: emails[m.key],
          isMe: m.key == user,
        ),
    ];
  }

  @override
  Future<void> inviteMember(
    String workspaceId,
    String email,
    String role,
  ) async {
    server._check();
    final user = _requireUser();
    if (server.role(workspaceId, user) != 'owner') {
      throw const CloudException('Only owners can invite');
    }
    final target = server.userIds[email.trim().toLowerCase()];
    if (target == null) {
      throw const CloudException('No account with that email');
    }
    server.members[workspaceId]!.putIfAbsent(target, () => role);
  }

  @override
  Future<List<PushItemResult>> pushOperations(List<Operation> ops) async {
    server._check();
    final user = _requireUser();
    final out = <PushItemResult>[];
    final sorted = [...ops]..sort((a, b) => a.lamport.compareTo(b.lamport));
    final results = <String, PushItemResult>{};
    for (final op in sorted) {
      final role = server.role(op.workspaceId, user);
      if (role == null || role == 'viewer') {
        results[op.id] = PushItemResult(
          id: op.id,
          status: 'rejected',
          errorCode: 'invalid_state',
        );
        continue;
      }
      if (server.deviceOwners[op.deviceId] != user) {
        results[op.id] = PushItemResult(
          id: op.id,
          status: 'rejected',
          errorCode: 'invalid_state',
          errorMessage: 'device not registered',
        );
        continue;
      }
      final dup = server.operations.any((e) => e.$2.id == op.id);
      if (dup) {
        results[op.id] = PushItemResult(id: op.id, status: 'duplicate');
        continue;
      }
      server.operations.add((++server._seq, op));
      results[op.id] = PushItemResult(id: op.id, status: 'accepted');
      server._changes.add(op.workspaceId);
    }
    for (final op in ops) {
      out.add(results[op.id]!);
    }
    return out;
  }

  @override
  Future<PullPage> pullOperations(
    String workspaceId, {
    required int sinceSeq,
    int limit = 500,
  }) async {
    server._check();
    final user = _requireUser();
    if (server.role(workspaceId, user) == null) {
      return PullPage(
        operations: const [],
        hasMore: false,
        nextSinceSeq: sinceSeq,
      );
    }
    final rows = server.operations
        .where((e) => e.$2.workspaceId == workspaceId && e.$1 > sinceSeq)
        .toList();
    final page = rows.take(limit).toList();
    return PullPage(
      operations: [for (final r in page) r.$2],
      hasMore: rows.length > limit,
      nextSinceSeq: page.isEmpty ? sinceSeq : page.last.$1,
    );
  }

  @override
  Stream<void> remoteChanges(String workspaceId) =>
      server._changes.stream.where((ws) => ws == workspaceId);

  @override
  Future<bool> hasBlob(String workspaceId, String address) async {
    server._check();
    return server.blobs.containsKey('$workspaceId/${blobKey(address)}');
  }

  @override
  Future<bool> uploadBlob(
    String workspaceId,
    String address,
    Uint8List ciphertext,
  ) async {
    server._check();
    final role = server.role(workspaceId, _requireUser());
    if (role == null || role == 'viewer') {
      throw const CloudException('Not allowed to upload', code: '403');
    }
    final path = '$workspaceId/${blobKey(address)}';
    if (server.blobs.containsKey(path)) return false;
    server.blobs[path] = Uint8List.fromList(ciphertext);
    return true;
  }

  @override
  Future<Uint8List?> downloadBlob(String workspaceId, String address) async {
    server._check();
    if (server.role(workspaceId, _requireUser()) == null) return null;
    return server.blobs['$workspaceId/${blobKey(address)}'];
  }

  @override
  Future<Json> requestReview(Json request) async {
    server._check();
    _requireUser();
    final key = '${request['from_version_id']}:${request['to_version_id']}';
    return server.reviews[key] ??
        {
          'status': 'completed',
          'cached': false,
          'provider': 'fake',
          'model': 'fake-reviewer-1',
          'prompt_version': 'v1',
          'summary':
              'Fake review of ${(request['files'] as List?)?.length ?? 0} changed files.',
          'changes': const <Object>[],
          'risks': const <Object>[],
          'recommendation': 'Advisory only: check the exact diff.',
        };
  }
}
