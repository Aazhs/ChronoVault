import '../core/contracts/contracts.dart';

/// The signed-in Supabase user (only what the app needs).
class CloudUser {
  const CloudUser({required this.id, required this.email});
  final String id;
  final String? email;
}

/// A row of `public.workspaces` the user can see, with their role.
class CloudWorkspace {
  const CloudWorkspace({
    required this.id,
    required this.name,
    required this.role,
    this.createdAt,
  });

  final String id;
  final String name;

  /// `owner`, `editor` or `viewer`.
  final String role;
  final DateTime? createdAt;

  bool get canWrite => role == 'owner' || role == 'editor';
}

class CloudMember {
  const CloudMember({
    required this.userId,
    required this.role,
    this.email,
    this.displayName,
    this.isMe = false,
  });

  factory CloudMember.fromJson(Json j) => CloudMember(
    userId: j['user_id'] as String,
    role: j['role'] as String,
    email: j['email'] as String?,
    displayName: j['display_name'] as String?,
    isMe: j['is_me'] as bool? ?? false,
  );

  final String userId;
  final String role;
  final String? email;
  final String? displayName;
  final bool isMe;
}

/// One entry of the `push_operations` response, in input order.
class PushItemResult {
  const PushItemResult({
    required this.id,
    required this.status,
    this.errorCode,
    this.errorMessage,
  });

  factory PushItemResult.fromJson(Json j) {
    final err = j['error'] as Map<String, dynamic>?;
    return PushItemResult(
      id: (j['id'] as String?) ?? '',
      status: j['status'] as String,
      errorCode: err?['code'] as String?,
      errorMessage: err?['message'] as String?,
    );
  }

  final String id;

  /// `accepted`, `duplicate` or `rejected`.
  final String status;
  final String? errorCode;
  final String? errorMessage;

  bool get stored => status == 'accepted' || status == 'duplicate';
}

/// A page of `pull_operations_by_seq`.
class PullPage {
  const PullPage({
    required this.operations,
    required this.hasMore,
    required this.nextSinceSeq,
  });

  final List<Operation> operations;
  final bool hasMore;
  final int nextSinceSeq;
}

/// Thrown by [CloudRepository] implementations.
class CloudException implements Exception {
  const CloudException(this.message, {this.offline = false, this.code});
  final String message;

  /// True when the failure is a network problem (retry later).
  final bool offline;
  final String? code;

  @override
  String toString() => 'CloudException($message)';
}
