import 'package:chronovault/core/prefs/app_preferences.dart';
import 'package:chronovault/core/prefs/secure_store.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  test('SharedPreferencesAppPreferences defaults and persistence', () async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferencesAppPreferences.load();
    expect(prefs.themeMode, ThemeMode.system);
    expect(prefs.onboardingDone, isFalse);
    expect(prefs.aiReviewConsent, isFalse);
    expect(prefs.lastWorkspace, isNull);
    expect(prefs.capturePreference('/w'), CapturePreference.enabled);
    await prefs.setCapturePreference('/w', CapturePreference.paused);
    await prefs.setThemeMode(ThemeMode.dark);
    await prefs.setLastWorkspace('/w');
    await prefs.setOnboardingDone(true);
    await prefs.setAiReviewConsent(true);
    final again = await SharedPreferencesAppPreferences.load();
    expect(again.capturePreference('/w'), CapturePreference.paused);
    expect(again.capturePreference('/another'), CapturePreference.enabled);
    expect(again.themeMode, ThemeMode.dark);
    expect(again.lastWorkspace, '/w');
    expect(again.onboardingDone, isTrue);
    expect(again.aiReviewConsent, isTrue);
    await again.setLastWorkspace(null);
    expect(again.lastWorkspace, isNull);
  });

  test('device id is generated once and persisted', () async {
    final store = InMemorySecureStore();
    final a = await loadOrCreateDeviceId(store);
    final b = await loadOrCreateDeviceId(store);
    expect(a, b);
    expect(a, matches(RegExp(r'^[0-9a-f-]{36}$')));
    await store.write(SecureKeys.accessToken, 't');
    expect(await store.read(SecureKeys.accessToken), 't');
    await store.delete(SecureKeys.accessToken);
    expect(await store.read(SecureKeys.accessToken), isNull);
  });
}
