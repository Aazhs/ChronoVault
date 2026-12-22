import 'dart:async';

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
  _FakePicker([this.pending]);
  final Completer<String>? pending;
  int requests = 0;
  @override
  bool get canPickFolder => true;
  @override
  Future<String?> pickFolder() async => '/picked';
  @override
  Future<String> defaultWorkspace() async {
    requests++;
    if (pending != null) return pending!.future;
    return '/app-folder';
  }
}

ProviderContainer _pump(
  WidgetTester tester, {
  required Size size,
  InMemoryAppPreferences? prefs,
  WorkspacePicker? picker,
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
      workspacePickerProvider.overrideWithValue(picker ?? _FakePicker()),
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

  testWidgets(
    'Get started allows one request and recovers from a folder error',
    (tester) async {
      final pending = Completer<String>();
      final picker = _FakePicker(pending);
      final prefs = InMemoryAppPreferences();
      final c = _pump(
        tester,
        size: const Size(360, 640),
        prefs: prefs,
        picker: picker,
      );
      await _start(tester, c);
      final start = find.byKey(const Key('start-local'));
      expect(find.textContaining('restore an earlier copy'), findsOneWidget);
      expect(tester.widget<FilledButton>(start).enabled, isTrue);
      await tester.tap(start);
      await tester.tap(start);
      await tester.pump();
      expect(picker.requests, 1);
      expect(find.text('Opening folder…'), findsOneWidget);
      expect(tester.widget<FilledButton>(start).enabled, isFalse);
      expect(
        tester
            .widget<TextButton>(
              find.widgetWithText(TextButton, 'Choose another folder'),
            )
            .enabled,
        isFalse,
      );
      pending.completeError(Exception('unavailable'));
      await tester.pumpAndSettle();
      expect(prefs.onboardingDone, isFalse);
      expect(tester.widget<FilledButton>(start).enabled, isTrue);
      await tester.tap(find.text('Choose another folder'));
      await tester.pumpAndSettle();
      expect(prefs.lastWorkspace, '/picked');
    },
  );

  testWidgets('first run goes through onboarding, then to the workspace', (
    tester,
  ) async {
    final prefs = InMemoryAppPreferences();
    final c = _pump(tester, size: const Size(390, 844), prefs: prefs);
    await _start(tester, c);
    expect(find.byType(OnboardingPage), findsOneWidget);

    await tester.tap(find.text('Get started'));
    await tester.pumpAndSettle();
    expect(find.byType(WorkspacePage), findsOneWidget);
    expect(prefs.lastWorkspace, '/app-folder');
    expect(prefs.onboardingDone, isTrue);
  });

  testWidgets('changing folders returns to Files after picking a folder', (
    tester,
  ) async {
    final prefs = InMemoryAppPreferences(
      onboardingDone: true,
      lastWorkspace: '/demo',
    );
    final c = _pump(tester, size: const Size(390, 844), prefs: prefs);
    await _start(tester, c);
    c.read(routerProvider).go(AppRoutes.onboardingRoute(change: true));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Choose another folder'));
    await tester.pumpAndSettle();
    expect(find.byType(WorkspacePage), findsOneWidget);
    expect(prefs.lastWorkspace, '/picked');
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
