import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../app/providers.dart';
import '../../cloud/cloud_models.dart';
import '../../cloud/cloud_providers.dart';
import '../../security/workspace_key.dart';

/// Supabase can restore a login after a restart, but the password-derived
/// account key lives only in memory. Reauthenticate only when a new workspace
/// needs that key. Previously opened workspaces have a device key.
Future<bool> ensureAccountAccess(
  BuildContext context,
  WidgetRef ref, {
  String? workspaceId,
}) async {
  final repo = ref.read(cloudRepositoryProvider);
  final user = repo?.currentUser;
  if (repo == null || user == null) return false;
  final storage = ref.read(secureStoreProvider);
  if ((await repo.accountKey)?.member == user.id) return true;
  if (workspaceId != null) {
    final store = WorkspaceKeyStore(storage, user.id, workspaceId);
    if (await store.read() != null ||
        await repo.accountEnvelope(user.id, workspaceId) == null) {
      return true;
    }
  }
  if (!context.mounted || repo.currentUser?.id != user.id) return false;
  final email = user.email;
  if (email == null) throw const CloudException('Sign in again to continue.');
  var input = '';
  final password = await showDialog<String>(
    context: context,
    builder: (context) {
      void submit() {
        if (input.isNotEmpty) Navigator.pop(context, input);
      }

      return AlertDialog(
        title: const Text('Confirm your password'),
        content: TextField(
          decoration: InputDecoration(labelText: 'Password for $email'),
          autofocus: true,
          obscureText: true,
          enableSuggestions: false,
          autocorrect: false,
          enableIMEPersonalizedLearning: false,
          onChanged: (v) => input = v,
          onSubmitted: (_) => submit(),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Cancel'),
          ),
          FilledButton(onPressed: submit, child: const Text('Continue')),
        ],
      );
    },
  );
  if (password == null || !context.mounted || repo.currentUser?.id != user.id) {
    return false;
  }
  final signedIn = await repo.signIn(email: email, password: password);
  if (signedIn.id != user.id || (await repo.accountKey)?.member != user.id) {
    throw const CloudException(
      'Could not unlock your account. Please try again.',
    );
  }
  return true;
}
