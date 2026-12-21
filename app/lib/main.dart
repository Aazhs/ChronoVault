import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'app/app.dart';
import 'app/crash_reporting.dart';
import 'app/providers.dart';
import 'cloud/cloud_config.dart';
import 'cloud/cloud_providers.dart';
import 'cloud/cloud_repository.dart';
import 'cloud/supabase_cloud_repository.dart';
import 'core/prefs/app_preferences.dart';
import 'core/prefs/secure_store.dart';

void main() {
  final reporter = LocalLogCrashReporter();
  runWithCrashReporting(reporter, () async {
    final prefs = await SharedPreferencesAppPreferences.load();
    final cloud = await _initCloud(reporter);
    runApp(
      ProviderScope(
        overrides: [
          preferencesProvider.overrideWithValue(prefs),
          secureStoreProvider.overrideWithValue(const FlutterSecureStore()),
          crashReporterProvider.overrideWithValue(reporter),
          cloudRepositoryProvider.overrideWithValue(cloud),
        ],
        child: const ChronoVaultApp(),
      ),
    );
  });
}

/// Connects to Supabase (CV-10). The app stays fully usable offline: any
/// failure here only disables cloud features.
Future<CloudRepository?> _initCloud(CrashReporter reporter) async {
  const config = CloudConfig.fromEnvironment;
  if (!CloudConfig.enabled || !config.isValid) return null;
  try {
    await Supabase.initialize(url: config.url, publishableKey: config.anonKey);
    return SupabaseCloudRepository(Supabase.instance.client);
  } on Object catch (e, st) {
    await reporter.record(e, st, context: 'supabase-init');
    return null;
  }
}
