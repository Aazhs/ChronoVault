import 'package:chronovault/app/app.dart';
import 'package:chronovault/app/providers.dart';
import 'package:chronovault/app/router.dart';
import 'package:chronovault/app/routes.dart';
import 'package:chronovault/core/mock/mock_core_service.dart';
import 'package:chronovault/core/prefs/app_preferences.dart';
import 'package:chronovault/features/compare/compare_page.dart';
import 'package:chronovault/features/editor/editor_page.dart';
import 'package:chronovault/features/history/history_page.dart';
import 'package:chronovault/features/onboarding/onboarding_page.dart';
import 'package:chronovault/features/onboarding/workspace_picker.dart';
import 'package:chronovault/features/settings/settings_page.dart';
import 'package:chronovault/features/workspace/workspace_page.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

class _FakePicker implements WorkspacePicker {
  @override
  bool get canPickFolder => true;
  @override
  Future<String?> pickFolder() async => '/picked';
  @override
  Future<String> defaultWorkspace() async => '/app-folder';
}

ProviderContainer _pump(
  WidgetTester tester, {
  required Size size,
  InMemoryAppPreferences? prefs,
}) {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = size;
  addTearDown(tester.view.reset);
  return ProviderContainer(
    overrides: [
      preferencesProvider.overrideWithValue(
        prefs ??
            InMemoryAppPreferences(
              onboardingDone: true,
              lastWorkspace: '/demo',
            ),
      ),
      coreServiceProvider.overrideWith((ref) {
        final s = MockCoreService(stepDelay: Duration.zero);
        ref.onDispose(s.dispose);
        return s;
      }),
      stateDirResolverProvider.overrideWithValue((_) async => '/state'),
      workspacePickerProvider.overrideWithValue(_FakePicker()),
    ],
  );
}

Future<void> _start(WidgetTester tester, ProviderContainer c) async {
  addTearDown(c.dispose);
  await tester.pumpWidget(
    UncontrolledProviderScope(container: c, child: const ChronoVaultApp()),
  );
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('phone: NavigationBar navigates between routes', (tester) async {
    final c = _pump(tester, size: const Size(390, 844));
    await _start(tester, c);

    expect(find.byType(WorkspacePage), findsOneWidget);
    expect(find.byType(NavigationBar), findsOneWidget);
    expect(find.byType(NavigationRail), findsNothing);

    await tester.tap(
      find.descendant(
        of: find.byType(NavigationBar),
        matching: find.text('History'),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byType(HistoryPage), findsOneWidget);

    await tester.tap(
      find.descendant(
        of: find.byType(NavigationBar),
        matching: find.text('Settings'),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byType(SettingsPage), findsOneWidget);
  });

  testWidgets('desktop: NavigationRail navigates between routes', (
    tester,
  ) async {
    final c = _pump(tester, size: const Size(1280, 800));
    await _start(tester, c);

    expect(find.byType(NavigationRail), findsOneWidget);
    expect(find.byType(NavigationBar), findsNothing);

    await tester.tap(
      find.descendant(
        of: find.byType(NavigationRail),
        matching: find.text('History'),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byType(HistoryPage), findsOneWidget);
  });

  testWidgets('parameterised routes receive query parameters', (tester) async {
    final c = _pump(tester, size: const Size(1280, 800));
    await _start(tester, c);
    final router = c.read(routerProvider);

    router.go(AppRoutes.editor('notes/todo.md'));
    await tester.pumpAndSettle();
    expect(
      tester.widget<EditorPage>(find.byType(EditorPage)).path,
      'notes/todo.md',
    );

    router.go(AppRoutes.compare('a', 'b'));
    await tester.pumpAndSettle();
    final page = tester.widget<ComparePage>(find.byType(ComparePage));
    expect((page.fromVersionId, page.toVersionId), ('a', 'b'));
  });

  testWidgets('first run goes through onboarding, then to the workspace', (
    tester,
  ) async {
    final prefs = InMemoryAppPreferences();
    final c = _pump(tester, size: const Size(390, 844), prefs: prefs);
    await _start(tester, c);
    expect(find.byType(OnboardingPage), findsOneWidget);

    await tester.tap(find.text('Choose workspace folder'));
    await tester.pumpAndSettle();
    expect(find.byType(WorkspacePage), findsOneWidget);
    expect(prefs.lastWorkspace, '/picked');
    expect(prefs.onboardingDone, isTrue);
  });

  testWidgets('data providers read from the mock core', (tester) async {
    final c = _pump(tester, size: const Size(390, 844));
    await _start(tester, c);
    final history = await c.read(historyProvider.future);
    expect(history.branches.length, 2);
    final stacks = await c.read(stackStateProvider.future);
    expect(stacks.canUndo, isTrue);

    await c.read(coreServiceProvider).undo();
    await tester.pumpAndSettle();
    final after = await c.read(stackStateProvider.future);
    expect(after.undo.length, stacks.undo.length - 1);
  });

  test('redirect rules', () {
    String? r(String loc, {bool done = true, bool ws = true}) => appRedirect(
      uri: Uri.parse(loc),
      onboardingDone: done,
      hasWorkspace: ws,
    );
    expect(r('/history', done: false), AppRoutes.onboarding);
    expect(r('/history', ws: false), AppRoutes.onboarding);
    expect(r('/onboarding', done: false), isNull);
    expect(r('/onboarding'), AppRoutes.workspace);
    expect(r('/onboarding?change=1'), isNull);
    expect(r('/'), AppRoutes.workspace);
    expect(r('/history'), isNull);
    expect(GoRouter, isNotNull);
  });
}
