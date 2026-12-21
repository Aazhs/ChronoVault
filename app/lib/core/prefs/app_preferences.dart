import 'package:material_ui/material_ui.dart' show ThemeMode;
import 'package:shared_preferences/shared_preferences.dart';

/// Non-secret local preferences. Secrets belong in [SecureStore].
///
/// Reads are synchronous (values are loaded at startup) so providers can
/// build UI without loading states.
abstract class AppPreferences {
  ThemeMode get themeMode;
  Future<void> setThemeMode(ThemeMode mode);

  /// Absolute path of the last opened workspace, or null.
  String? get lastWorkspace;
  Future<void> setLastWorkspace(String? path);

  bool get onboardingDone;
  Future<void> setOnboardingDone(bool done);

  /// Opt-in consent for AI Version Review (CV-13). Defaults to false.
  bool get aiReviewConsent;
  Future<void> setAiReviewConsent(bool consent);
}

class SharedPreferencesAppPreferences implements AppPreferences {
  SharedPreferencesAppPreferences(this._prefs);

  static const keyThemeMode = 'theme_mode';
  static const keyLastWorkspace = 'last_workspace';
  static const keyOnboardingDone = 'onboarding_done';
  static const keyAiReviewConsent = 'ai_review_consent';

  final SharedPreferences _prefs;

  static Future<SharedPreferencesAppPreferences> load() async =>
      SharedPreferencesAppPreferences(await SharedPreferences.getInstance());

  @override
  ThemeMode get themeMode {
    final name = _prefs.getString(keyThemeMode);
    return ThemeMode.values.firstWhere(
      (m) => m.name == name,
      orElse: () => ThemeMode.system,
    );
  }

  @override
  Future<void> setThemeMode(ThemeMode mode) =>
      _prefs.setString(keyThemeMode, mode.name);

  @override
  String? get lastWorkspace => _prefs.getString(keyLastWorkspace);

  @override
  Future<void> setLastWorkspace(String? path) => path == null
      ? _prefs.remove(keyLastWorkspace)
      : _prefs.setString(keyLastWorkspace, path);

  @override
  bool get onboardingDone => _prefs.getBool(keyOnboardingDone) ?? false;

  @override
  Future<void> setOnboardingDone(bool done) =>
      _prefs.setBool(keyOnboardingDone, done);

  @override
  bool get aiReviewConsent => _prefs.getBool(keyAiReviewConsent) ?? false;

  @override
  Future<void> setAiReviewConsent(bool consent) =>
      _prefs.setBool(keyAiReviewConsent, consent);
}

/// In-memory fake for tests and the default provider value.
class InMemoryAppPreferences implements AppPreferences {
  InMemoryAppPreferences({
    this.themeMode = ThemeMode.system,
    this.lastWorkspace,
    this.onboardingDone = false,
    this.aiReviewConsent = false,
  });

  @override
  ThemeMode themeMode;
  @override
  String? lastWorkspace;
  @override
  bool onboardingDone;
  @override
  bool aiReviewConsent;

  @override
  Future<void> setThemeMode(ThemeMode mode) async => themeMode = mode;
  @override
  Future<void> setLastWorkspace(String? path) async => lastWorkspace = path;
  @override
  Future<void> setOnboardingDone(bool done) async => onboardingDone = done;
  @override
  Future<void> setAiReviewConsent(bool consent) async =>
      aiReviewConsent = consent;
}
