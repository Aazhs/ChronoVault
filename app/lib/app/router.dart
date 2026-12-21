import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../features/auth/sign_in_page.dart';
import '../features/compare/compare_page.dart';
import '../features/editor/editor_page.dart';
import '../features/history/file_history_page.dart';
import '../features/history/history_page.dart';
import '../features/onboarding/onboarding_page.dart';
import '../features/recovery/recovery_page.dart';
import '../features/review/review_page.dart';
import '../features/settings/settings_page.dart';
import '../features/stacks/stacks_page.dart';
import '../features/sync/sync_page.dart';
import '../features/workspace/workspace_page.dart';
import 'providers.dart';
import 'routes.dart';
import 'shell/app_shell.dart';

final rootNavigatorKey = GlobalKey<NavigatorState>(debugLabel: 'root');

/// Router guard rules: users without finished onboarding or a workspace are
/// sent to `/onboarding`; `/` forwards to `/workspace`.
String? appRedirect({
  required Uri uri,
  required bool onboardingDone,
  required bool hasWorkspace,
}) {
  final path = uri.path;
  final ready = onboardingDone && hasWorkspace;
  if (!ready) return path == AppRoutes.onboarding ? null : AppRoutes.onboarding;
  if (path == '/') return AppRoutes.workspace;
  if (path == AppRoutes.onboarding && uri.queryParameters['change'] != '1') {
    return AppRoutes.workspace;
  }
  return null;
}

final routerProvider = Provider<GoRouter>((ref) {
  final refresh = ValueNotifier<int>(0);
  ref.listen(onboardingDoneProvider, (_, _) => refresh.value++);
  ref.listen(workspaceRootProvider, (_, _) => refresh.value++);
  ref.onDispose(refresh.dispose);

  final router = GoRouter(
    navigatorKey: rootNavigatorKey,
    initialLocation: AppRoutes.workspace,
    refreshListenable: refresh,
    redirect: (context, state) => appRedirect(
      uri: state.uri,
      onboardingDone: ref.read(onboardingDoneProvider),
      hasWorkspace: ref.read(workspaceRootProvider) != null,
    ),
    routes: [
      GoRoute(path: '/', redirect: (_, _) => AppRoutes.workspace),
      GoRoute(
        path: AppRoutes.onboarding,
        builder: (_, _) => const OnboardingPage(),
      ),
      GoRoute(
        path: AppRoutes.signIn,
        parentNavigatorKey: rootNavigatorKey,
        builder: (_, _) => const SignInPage(),
      ),
      GoRoute(
        path: AppRoutes.compareBase,
        parentNavigatorKey: rootNavigatorKey,
        builder: (_, state) => ComparePage(
          fromVersionId: state.uri.queryParameters['from'] ?? '',
          toVersionId: state.uri.queryParameters['to'] ?? '',
        ),
      ),
      GoRoute(
        path: AppRoutes.reviewBase,
        parentNavigatorKey: rootNavigatorKey,
        builder: (_, state) => ReviewPage(
          fromVersionId: state.uri.queryParameters['from'] ?? '',
          toVersionId: state.uri.queryParameters['to'] ?? '',
        ),
      ),
      GoRoute(
        path: AppRoutes.editorBase,
        parentNavigatorKey: rootNavigatorKey,
        builder: (_, state) =>
            EditorPage(path: state.uri.queryParameters['path'] ?? ''),
      ),
      GoRoute(
        path: AppRoutes.fileHistoryBase,
        parentNavigatorKey: rootNavigatorKey,
        builder: (_, state) =>
            FileHistoryPage(path: state.uri.queryParameters['path'] ?? ''),
      ),
      ShellRoute(
        builder: (context, state, child) =>
            AppShell(location: state.uri.path, child: child),
        routes: [
          GoRoute(
            path: AppRoutes.workspace,
            builder: (_, _) => const WorkspacePage(),
          ),
          GoRoute(
            path: AppRoutes.history,
            builder: (_, _) => const HistoryPage(),
          ),
          GoRoute(
            path: AppRoutes.recovery,
            builder: (_, _) => const RecoveryPage(),
          ),
          GoRoute(
            path: AppRoutes.stacks,
            builder: (_, _) => const StacksPage(),
          ),
          GoRoute(path: AppRoutes.sync, builder: (_, _) => const SyncPage()),
          GoRoute(
            path: AppRoutes.settings,
            builder: (_, _) => const SettingsPage(),
          ),
        ],
      ),
    ],
  );
  ref.onDispose(router.dispose);
  return router;
});
