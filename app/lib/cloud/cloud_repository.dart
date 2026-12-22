import 'dart:typed_data';

import '../core/contracts/contracts.dart';
import '../security/account_key.dart';
import 'cloud_models.dart';

/// Everything the app needs from the cloud backend (Supabase). Feature code
/// and the sync engine depend on this interface only, so tests and offline
/// demos run on [FakeCloudRepository]. Privileged work stays server-side (RLS,
/// RPCs, Edge Functions); the app only ever holds the anon key.
abstract class CloudRepository {
  /// Whether a real backend is configured (false for the offline fake).
  bool get isConfigured;

  CloudUser? get currentUser;

  /// Emits the user on sign-in/out and token refresh.
  Stream<CloudUser?> get userChanges;

  Future<CloudUser> signIn({required String email, required String password});

  /// Returns the user when a session started right away, or null when the
  /// project requires email confirmation first.
  Future<CloudUser?> signUp({
    required String email,
    required String password,
    String? emailRedirectTo,
  });

  Future<void> signOut();

  /// Upserts this device into `public.devices` (needed before pushing).
  Future<void> registerDevice({
    required String deviceId,
    required String name,
    required String platform,
  });

  Future<List<CloudWorkspace>> listWorkspaces();

  /// Only available following password authentication in this session.
  Future<AccountKey?> get accountKey;

  /// Atomically create a workspace with its wrapped key. Without a folder
  /// name this is the first-device bootstrap, which must be unique.
  Future<void> createAccountWorkspace(
    String member,
    String id,
    String envelope, {
    String? folderName,
  });
  Future<String?> accountEnvelope(String member, String workspace);

  /// Creates `public.workspaces` with [id] = the core's workspace id, so every
  /// device's history shares one root. The creator becomes owner.
  Future<CloudWorkspace> createWorkspace({
    required String id,
    required String name,
  });

  Future<List<CloudMember>> listMembers(String workspaceId);

  /// Owners only. Throws [CloudException] when the email has no account.
  Future<void> inviteMember(String workspaceId, String email, String role);

  /// `push_operations`; results are in input order.
  Future<List<PushItemResult>> pushOperations(List<Operation> operations);

  /// `pull_operations_by_seq`.
  Future<PullPage> pullOperations(
    String workspaceId, {
    required int sinceSeq,
    int limit = 500,
  });

  /// Signals that [workspaceId] may have new operations, including after
  /// a Realtime subscription joins or reconnects. Debounced by the caller.
  Stream<void> remoteChanges(String workspaceId);

  /// Ciphertext only, addressed by a workspace HMAC (64 lowercase hex).
  Future<bool> hasBlob(String workspaceId, String address);

  /// True only when this request created the object. A concurrent upload
  /// winning the race is a successful deduplication, with no receipt.
  Future<bool> uploadBlob(
    String workspaceId,
    String address,
    Uint8List ciphertext,
  );

  /// Null when the blob is not stored.
  Future<Uint8List?> downloadBlob(String workspaceId, String address);

  /// Calls the `review-version` Edge Function (CV-13). Returns its JSON.
  Future<Json> requestReview(Json request);
}

/// Reject core plaintext hash references and invalid object paths.
String blobKey(String address) {
  if (!RegExp(r'^[0-9a-f]{64}$').hasMatch(address)) {
    throw const CoreException(CoreErrorCode.invalidArgument);
  }
  return address;
}
