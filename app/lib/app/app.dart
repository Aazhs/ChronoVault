import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../cloud/cloud_providers.dart';
import '../l10n/app_localizations.dart';
import '../features/common/core_ui.dart';
import 'providers.dart';
import 'router.dart';
import 'theme.dart';
import 'workspace_capture.dart';

/// A suspended phone can miss Realtime inserts without ever going offline.
final syncLifecycleProvider = Provider.autoDispose<void>((ref) {
  final listener = AppLifecycleListener(
    onResume: () {
      if (ref.read(cloudRepositoryProvider)?.currentUser == null) return;
      ref.invalidate(cloudWorkspacesProvider);
      ref.read(syncControllerProvider.notifier).catchUp();
    },
  );
  ref.onDispose(listener.dispose);
});

class ChronoVaultApp extends ConsumerWidget {
  const ChronoVaultApp({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    // Keep the session active across route changes without rebuilding the app
    // on every watcher status update.
    ref.listen(workspaceCaptureProvider, (_, _) {});
    ref.watch(syncLifecycleProvider);
    return MaterialApp.router(
      onGenerateTitle: (context) => AppLocalizations.of(context).appTitle,
      theme: buildTheme(Brightness.light),
      darkTheme: buildTheme(Brightness.dark),
      themeMode: ref.watch(themeModeProvider),
      routerConfig: ref.watch(routerProvider),
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      builder: (context, child) =>
          CoreShortcuts(child: child ?? const SizedBox.shrink()),
    );
  }
}
