/// Supabase connection settings (CV-10).
///
/// Defaults point at the ChronoVault production project. The publishable key
/// is designed to ship inside client apps: every table is protected by RLS and
/// privileged work runs in RPCs/Edge Functions. Never put the service-role key
/// here. Override per build with
/// `--dart-define=SUPABASE_URL=... --dart-define=SUPABASE_ANON_KEY=...`
/// (for example a local `supabase start` stack), or disable the cloud with
/// `--dart-define=CV_CLOUD=off`.
class CloudConfig {
  const CloudConfig({required this.url, required this.anonKey});

  static const fromEnvironment = CloudConfig(
    url: String.fromEnvironment(
      'SUPABASE_URL',
      defaultValue: 'https://mpnnkmdhvvijcvdvdehf.supabase.co',
    ),
    anonKey: String.fromEnvironment(
      'SUPABASE_ANON_KEY',
      defaultValue: 'sb_publishable_9_Qe7SR3UDJPQ0ppeO2W9Q_w42_sFKW',
    ),
  );

  static const enabled =
      String.fromEnvironment('CV_CLOUD', defaultValue: 'on') != 'off';

  /// Native auth callback used for email confirmation and password recovery.
  /// Keep this in Supabase Authentication > URL Configuration as an allowed
  /// redirect URL. It can be overridden for a branded production scheme with
  /// `--dart-define=CV_AUTH_REDIRECT_URI=...`.
  static const authRedirectUri = String.fromEnvironment(
    'CV_AUTH_REDIRECT_URI',
    defaultValue: 'chronovault://auth-callback',
  );

  final String url;
  final String anonKey;

  bool get isValid => url.startsWith('https://') || url.startsWith('http://');
}
