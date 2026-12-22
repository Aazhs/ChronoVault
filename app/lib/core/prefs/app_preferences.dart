import 'package:material_ui/material_ui.dart' show ThemeMode;
import 'package:shared_preferences/shared_preferences.dart';

/// Consent is local to one folder. Manual pause survives a relaunch.
enum CapturePreference { off, enabled, paused }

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

  /// Cloud workspace id a local folder is linked to (CV-10), or null.
  String? linkedWorkspaceId(String workspaceRoot);
  Future<void> setLinkedWorkspaceId(String workspaceRoot, String? id);

  /// Stopping sync retains the local store identity so it can still open.
  bool syncStopped(String root);
  Future<void> setSyncStopped(String root, bool stopped);

  /// Last pulled `server_seq` per cloud workspace (CV-10).
  int pullCursor(String workspaceId);
  Future<void> setPullCursor(String workspaceId, int seq);

  CapturePreference capturePreference(String root);
  Future<void> setCapturePreference(String root, CapturePreference value);

  /// Sync automatically (on changes, realtime and reconnect). Default true.
  bool get autoSync;
  Future<void> setAutoSync(bool value);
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

  @override
  String? linkedWorkspaceId(String workspaceRoot) =>
      _prefs.getString('linked_ws:$workspaceRoot');

  @override
  Future<void> setLinkedWorkspaceId(String workspaceRoot, String? id) =>
      id == null
      ? _prefs.remove('linked_ws:$workspaceRoot')
      : _prefs.setString('linked_ws:$workspaceRoot', id);

  @override
  bool syncStopped(String root) =>
      _prefs.getBool('sync_stopped:$root') ?? false;

  @override
  Future<void> setSyncStopped(String root, bool stopped) async {
    if (!await _prefs.setBool('sync_stopped:$root', stopped)) {
      throw StateError('Could not save sync preference');
    }
  }

  @override
  int pullCursor(String workspaceId) =>
      _prefs.getInt('pull_cursor:$workspaceId') ?? 0;

  @override
  Future<void> setPullCursor(String workspaceId, int seq) =>
      _prefs.setInt('pull_cursor:$workspaceId', seq);

  @override
  CapturePreference capturePreference(String root) {
    final name = _prefs.getString('capture:$root');
    return CapturePreference.values.where((v) => v.name == name).firstOrNull ??
        CapturePreference.enabled;
  }

  @override
  Future<void> setCapturePreference(
    String root,
    CapturePreference value,
  ) async {
    if (!await _prefs.setString('capture:$root', value.name)) {
      throw StateError('Could not save capture preference');
    }
  }

  @override
  bool get autoSync => _prefs.getBool('auto_sync') ?? true;

  @override
  Future<void> setAutoSync(bool value) => _prefs.setBool('auto_sync', value);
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

  final _capture = <String, CapturePreference>{};
  @override
  CapturePreference capturePreference(String root) =>
      _capture[root] ?? CapturePreference.enabled;
  @override
  Future<void> setCapturePreference(
    String root,
    CapturePreference value,
  ) async {
    _capture[root] = value;
  }

  final Map<String, String> linked = {};
  final Map<String, int> cursors = {};
  @override
  bool autoSync = true;

  @override
  String? linkedWorkspaceId(String workspaceRoot) => linked[workspaceRoot];
  @override
  Future<void> setLinkedWorkspaceId(String workspaceRoot, String? id) async =>
      id == null ? linked.remove(workspaceRoot) : linked[workspaceRoot] = id;
  final _stopped = <String>{};
  @override
  bool syncStopped(String root) => _stopped.contains(root);
  @override
  Future<void> setSyncStopped(String root, bool stopped) async {
    stopped ? _stopped.add(root) : _stopped.remove(root);
  }

  @override
  int pullCursor(String workspaceId) => cursors[workspaceId] ?? 0;
  @override
  Future<void> setPullCursor(String workspaceId, int seq) async =>
      cursors[workspaceId] = seq;
  @override
  Future<void> setAutoSync(bool value) async => autoSync = value;
}
