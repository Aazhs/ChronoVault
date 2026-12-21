import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'app/app.dart';
import 'app/providers.dart';
import 'core/prefs/app_preferences.dart';
import 'core/prefs/secure_store.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final prefs = await SharedPreferencesAppPreferences.load();
  runApp(
    ProviderScope(
      overrides: [
        preferencesProvider.overrideWithValue(prefs),
        secureStoreProvider.overrideWithValue(const FlutterSecureStore()),
      ],
      child: const ChronoVaultApp(),
    ),
  );
}
