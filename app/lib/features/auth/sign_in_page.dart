import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../app/routes.dart';
import '../../cloud/cloud_config.dart';
import '../../cloud/cloud_models.dart';
import '../../cloud/cloud_providers.dart';
import '../../l10n/app_localizations.dart';
import '../common/core_ui.dart';

/// Route `/sign-in` (CV-10): email + password sign-in and sign-up against
/// Supabase Auth. The app keeps working offline without an account.
class SignInPage extends ConsumerStatefulWidget {
  const SignInPage({super.key});

  @override
  ConsumerState<SignInPage> createState() => _SignInPageState();
}

class _SignInPageState extends ConsumerState<SignInPage> {
  final _form = GlobalKey<FormState>();
  final _email = TextEditingController();
  final _password = TextEditingController();
  bool _signUp = false;
  bool _busy = false;
  bool _obscure = true;
  String? _error;
  String? _info;

  @override
  void dispose() {
    _email.dispose();
    _password.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (!_form.currentState!.validate()) return;
    final repo = ref.read(cloudRepositoryProvider);
    if (repo == null) return;
    setState(() {
      _busy = true;
      _error = null;
      _info = null;
    });
    try {
      if (_signUp) {
        final user = await repo.signUp(
          email: _email.text,
          password: _password.text,
          emailRedirectTo: kIsWeb ? null : CloudConfig.authRedirectUri,
        );
        if (user == null) {
          setState(() {
            _info =
                'Check your email to confirm the account, then sign in here.';
            _signUp = false;
          });
          return;
        }
      } else {
        await repo.signIn(email: _email.text, password: _password.text);
      }
      if (mounted) {
        showMessage(context, 'Signed in');
        context.go(AppRoutes.sync);
      }
    } on CloudException catch (e) {
      setState(
        () => _error = e.offline
            ? "You're offline. Connect to the internet to sign in."
            : e.message,
      );
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final repo = ref.watch(cloudRepositoryProvider);
    final theme = Theme.of(context);
    return Scaffold(
      appBar: AppBar(
        title: Text(_signUp ? 'Create account' : l10n.titleSignIn),
      ),
      body: repo == null
          ? const EmptyState(
              icon: Icons.cloud_off_outlined,
              title: 'Cloud sync is not available in this build',
              message: 'ChronoVault still works fully offline.',
            )
          : Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 420),
                child: Form(
                  key: _form,
                  child: AutofillGroup(
                    child: ListView(
                      padding: const EdgeInsets.all(24),
                      shrinkWrap: true,
                      children: [
                        Icon(
                          Icons.cloud_sync_outlined,
                          size: 56,
                          color: theme.colorScheme.primary,
                        ),
                        const SizedBox(height: 12),
                        Text(
                          'Sync your workspace history across devices. '
                          'Your files stay on this device first; the cloud '
                          'keeps a copy of the history.',
                          textAlign: TextAlign.center,
                          style: theme.textTheme.bodyMedium,
                        ),
                        const SizedBox(height: 24),
                        TextFormField(
                          key: const Key('email'),
                          controller: _email,
                          keyboardType: TextInputType.emailAddress,
                          autofillHints: const [AutofillHints.email],
                          decoration: const InputDecoration(
                            labelText: 'Email',
                            border: OutlineInputBorder(),
                          ),
                          validator: (v) =>
                              v == null ||
                                  !v.contains('@') ||
                                  v.trim().length < 3
                              ? 'Enter your email'
                              : null,
                        ),
                        const SizedBox(height: 12),
                        TextFormField(
                          key: const Key('password'),
                          controller: _password,
                          obscureText: _obscure,
                          autofillHints: [
                            _signUp
                                ? AutofillHints.newPassword
                                : AutofillHints.password,
                          ],
                          decoration: InputDecoration(
                            labelText: 'Password',
                            border: const OutlineInputBorder(),
                            suffixIcon: IconButton(
                              tooltip: _obscure
                                  ? 'Show password'
                                  : 'Hide password',
                              icon: Icon(
                                _obscure
                                    ? Icons.visibility_outlined
                                    : Icons.visibility_off_outlined,
                              ),
                              onPressed: () =>
                                  setState(() => _obscure = !_obscure),
                            ),
                          ),
                          validator: (v) => v == null || v.length < 8
                              ? 'Use at least 8 characters'
                              : null,
                          onFieldSubmitted: (_) => _submit(),
                        ),
                        if (_error != null) ...[
                          const SizedBox(height: 12),
                          Text(
                            _error!,
                            style: TextStyle(color: theme.colorScheme.error),
                          ),
                        ],
                        if (_info != null) ...[
                          const SizedBox(height: 12),
                          Text(_info!),
                        ],
                        const SizedBox(height: 20),
                        FilledButton(
                          key: const Key('submit'),
                          onPressed: _busy ? null : _submit,
                          child: _busy
                              ? const SizedBox.square(
                                  dimension: 18,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 2,
                                  ),
                                )
                              : Text(_signUp ? 'Create account' : 'Sign in'),
                        ),
                        TextButton(
                          onPressed: _busy
                              ? null
                              : () => setState(() {
                                  _signUp = !_signUp;
                                  _error = null;
                                }),
                          child: Text(
                            _signUp
                                ? 'Have an account? Sign in'
                                : 'New here? Create an account',
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
    );
  }
}
