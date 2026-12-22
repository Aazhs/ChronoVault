import 'dart:async';

import 'package:chronovault/app/app.dart';
import 'package:chronovault/app/providers.dart';
import 'package:chronovault/core/contracts/contracts.dart';
import 'package:chronovault/core/core_service.dart';
import 'package:chronovault/core/mock/mock_core_service.dart';
import 'package:chronovault/core/prefs/app_preferences.dart';
import 'package:chronovault/features/workspace/workspace_page.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

class _QueueCore extends MockCoreService {
  int calls = 0;
  @override
  Future<List<QueuedOperation>> syncPending() async {
    calls++;
    return [
      for (final state in [QueueState.failed, QueueState.pending])
        QueuedOperation(
          state: state,
          attempts: 1,
          operation: Operation(
            id: state.name,
            workspaceId: 'workspace',
            deviceId: 'device',
            kind: OperationKind.move,
            path: 'old',
            newPath: 'new',
            versionId: 'version',
            lamport: 1,
            createdAt: DateTime.utc(2026),
            idempotencyKey: state.name,
          ),
        ),
    ];
  }
}

void main() {
  test('waits for session and preserves failed moves', () async {
    final ready = Completer<bool>();
    final core = _QueueCore();
    addTearDown(core.dispose);
    final container = ProviderContainer(
      overrides: [
        coreServiceProvider.overrideWithValue(core),
        coreSessionProvider.overrideWith((ref) => ready.future),
      ],
    );
    addTearDown(container.dispose);
    final subscription = container.listen(
      workspacePendingFilesProvider.future,
      (_, _) {},
    );
    await Future<void>.delayed(Duration.zero);
    expect(core.calls, 0);
    ready.complete(true);
    expect(await subscription.read(), {
      'old': QueueState.failed,
      'new': QueueState.failed,
    });
  });

  for (final mode in [ThemeMode.light, ThemeMode.dark]) {
    testWidgets('compact explorer in $mode', (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(360, 800);
      addTearDown(tester.view.reset);
      final name = '${'long' * 30}.txt';
      final deep = '${'dir/' * 12}$name';
      final core = MockCoreService(stepDelay: Duration.zero);
      addTearDown(core.dispose);
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            preferencesProvider.overrideWithValue(
              InMemoryAppPreferences(
                themeMode: mode,
                onboardingDone: true,
                lastWorkspace: '/demo',
              ),
            ),
            coreServiceProvider.overrideWithValue(core),
            stateDirResolverProvider.overrideWithValue((_) async => '/state'),
            workspaceFilesProvider.overrideWith(
              (ref) async => [
                for (final path in [
                  'src/a',
                  'src/b',
                  'build/output',
                  deep,
                  'root',
                ])
                  WorkspaceFile(path: path, size: 1),
              ],
            ),
            workspacePendingFilesProvider.overrideWith(
              (ref) async => {
                'src/a': QueueState.failed,
                'src/b': QueueState.pending,
                deep: QueueState.inFlight,
              },
            ),
          ],
          child: const ChronoVaultApp(),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Search 4 files'), findsOneWidget);
      expect(find.byTooltip('Sync failed'), findsOneWidget);
      expect(find.byTooltip('Unsynced'), findsOneWidget);
      await tester.tap(find.text('src'));
      await tester.pumpAndSettle();
      expect(find.byTooltip('Sync failed'), findsNWidgets(2));
      expect(find.byTooltip('Unsynced'), findsNWidgets(2));
      expect(
        tester.getTopLeft(find.text('b')).dy -
            tester.getTopLeft(find.text('a')).dy,
        lessThanOrEqualTo(48),
      );
      await tester.enterText(find.byType(TextField), 'long');
      await tester.pumpAndSettle();
      expect(find.text('1 found'), findsOneWidget);
      expect(tester.widget<Text>(find.text(name)).maxLines, 1);
      await tester.enterText(find.byType(TextField), 'missing-file');
      await tester.pumpAndSettle();
      expect(find.textContaining('No matching files'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }
}
