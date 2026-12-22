import 'dart:async';
import 'dart:convert';

import 'package:chronovault/app/app.dart';
import 'package:chronovault/app/crash_reporting.dart';
import 'package:chronovault/app/providers.dart';
import 'package:chronovault/app/router.dart';
import 'package:chronovault/app/routes.dart';
import 'package:chronovault/cloud/cloud_providers.dart';
import 'package:chronovault/cloud/fake_cloud_repository.dart';
import 'package:chronovault/cloud/sync_engine.dart';
import 'package:chronovault/core/contracts/contracts.dart';
import 'package:chronovault/features/onboarding/workspace_picker.dart';
import 'package:chronovault/features/sync/sync_page.dart';
import 'package:chronovault/l10n/app_localizations.dart';
import 'package:chronovault/core/factory/core_factory.dart';
import 'package:chronovault/core/mock/mock_core_service.dart';
import 'package:chronovault/core/prefs/app_preferences.dart';
import 'package:chronovault/security/workspace_key.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

class _PendingSync extends SyncController {
  final pending = Completer<WorkspaceKeyPhase>();

  @override
  SyncState build() => const SyncState(phase: SyncPhase.notLinked);

  @override
  Future<WorkspaceKeyPhase> connectAccountFolder(
    String folder, {
    String? workspaceId,
  }) => pending.future;
}

class _ProjectPicker implements WorkspacePicker {
  @override
  bool get canPickFolder => true;
  @override
  Future<String> defaultWorkspace() async => '/demo';
  @override
  Future<String> pickFolder() async => '/projects/minak';
}

class _Reporter extends LocalLogCrashReporter {
  @override
  Future<String?> logPath() async => '/logs/crash.log';
}

extension on WidgetTester {
  Future<ProviderContainer> start([
    String route = AppRoutes.workspace,
    bool allowAccountBootstrap = false,
  ]) async {
    view.devicePixelRatio = 1;
    view.physicalSize = const Size(1200, 1600);
    addTearDown(view.reset);
    final container = ProviderContainer(
      overrides: [
        workspacePickerProvider.overrideWithValue(_ProjectPicker()),
        preferencesProvider.overrideWithValue(
          InMemoryAppPreferences(onboardingDone: true, lastWorkspace: '/demo'),
        ),
        coreSelectionProvider.overrideWith((ref) {
          final core = MockCoreService(
            seedDemo: !allowAccountBootstrap,
            stepDelay: Duration.zero,
          );
          ref.onDispose(core.dispose);
          return CoreSelection(core, CoreBackend.mock, 'test');
        }),
        stateDirResolverProvider.overrideWithValue((_) async => '/state'),
        cloudRepositoryProvider.overrideWithValue(
          FakeCloudRepository(FakeCloudServer()),
        ),
        onlineProvider.overrideWith((_) => Stream.value(true)),
        crashReporterProvider.overrideWithValue(_Reporter()),
        if (!allowAccountBootstrap)
          accountSyncBootstrapProvider.overrideWith((_) async => null),
      ],
    );
    addTearDown(container.dispose);
    await pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: const ChronoVaultApp(),
      ),
    );
    await pumpAndSettle();
    if (route != AppRoutes.workspace) await go(container, route);
    return container;
  }

  Future<void> go(ProviderContainer container, String route) async {
    container.read(routerProvider).go(route);
    await pumpAndSettle();
  }

  Future<void> tapAndSettle(Finder target) async {
    await tap(target);
    await pumpAndSettle();
  }
}

void main() {
  testWidgets(
    'workspace creates a file and lists it after leaving the editor',
    (tester) async {
      final c = await tester.start();
      for (final name in ['README.md', 'notes', 'src']) {
        expect(find.text(name), findsOneWidget);
      }
      await tester.tapAndSettle(find.text('notes'));
      expect(find.text('todo.md'), findsOneWidget);
      await tester.tapAndSettle(find.text('New file'));
      await tester.enterText(
        find.descendant(
          of: find.byType(AlertDialog),
          matching: find.byType(TextField),
        ),
        'today.md',
      );
      await tester.tapAndSettle(find.text('Create'));
      expect(find.text('today.md'), findsOneWidget);
      c.read(routerProvider).pop();
      await tester.pumpAndSettle();
      expect(find.text('today.md'), findsOneWidget);
    },
  );

  testWidgets('editor saves one version and undo restores the original file', (
    tester,
  ) async {
    final c = await tester.start(AppRoutes.editor('src/hello.txt'));
    final core = c.read(coreServiceProvider);
    final before = await core.history();
    expect(find.text('hello\nworld\n'), findsOneWidget);
    await tester.enterText(find.byType(EditableText), 'changed');
    await tester.pump();
    await tester.tapAndSettle(find.text('Save'));
    expect(
      (await core.history()).versions,
      hasLength(before.versions.length + 1),
    );
    expect(utf8.decode(await core.readFile('src/hello.txt')), 'changed');
    await core.undo();
    expect(utf8.decode(await core.readFile('src/hello.txt')), 'hello\nworld\n');
  });

  testWidgets('history offers comparison after two versions are selected', (
    tester,
  ) async {
    await tester.start(AppRoutes.history);
    for (final label in ['All branches', 'main (current)', 'experiment']) {
      expect(find.widgetWithText(ChoiceChip, label), findsOneWidget);
    }
    await tester.tapAndSettle(find.text('create README.md'));
    expect(find.text('Compare'), findsNothing);
    await tester.tapAndSettle(find.text('edit README.md'));
    expect(
      find.widgetWithText(FloatingActionButton, 'Compare'),
      findsOneWidget,
    );
  });

  testWidgets('compare displays removed and added lines of a modified file', (
    tester,
  ) async {
    final c = await tester.start();
    final core = c.read(coreServiceProvider);
    final before = (await core.history()).head;
    await core.execute(
      OperationRequest.edit('src/hello.txt', 'hello\nthere\n'),
    );
    await tester.go(c, AppRoutes.compare(before, (await core.history()).head));
    for (final label in [
      'modified',
      'src/hello.txt',
      '-',
      'world',
      '+',
      'there',
    ]) {
      expect(find.text(label), findsOneWidget);
    }
  });

  testWidgets('recovery brings back a deleted file with its contents', (
    tester,
  ) async {
    final c = await tester.start();
    final core = c.read(coreServiceProvider);
    await core.execute(OperationRequest.delete('src/hello.txt'));
    await tester.go(c, AppRoutes.recovery);
    final row = find.widgetWithText(ListTile, 'src/hello.txt');
    await tester.tapAndSettle(
      find.descendant(of: row, matching: find.text('Bring back')),
    );
    expect(utf8.decode(await core.readFile('src/hello.txt')), 'hello\nworld\n');
    expect(row, findsNothing);
  });

  testWidgets('Undo top moves an item from undo to redo', (tester) async {
    await tester.start(AppRoutes.stacks);
    expect(find.text('Undo stack (2)'), findsOneWidget);
    expect(find.text('Redo stack (1)'), findsOneWidget);
    await tester.tapAndSettle(find.text('Undo top'));
    expect(find.text('Undo stack (1)'), findsOneWidget);
    expect(find.text('Redo stack (2)'), findsOneWidget);
  });

  testWidgets('time travel restores an earlier revision', (tester) async {
    final c = await tester.start(AppRoutes.fileHistory('README.md'));
    final core = c.read(coreServiceProvider);
    expect(find.byType(Slider), findsOneWidget);
    expect(
      utf8.decode(await core.readFile('README.md')),
      contains('Every change is recorded.'),
    );
    await tester.tapAndSettle(find.byTooltip('Older'));
    await tester.tapAndSettle(find.text('Restore this version'));
    expect(
      utf8.decode(await core.readFile('README.md')),
      '# Demo workspace\n\nWelcome to ChronoVault.\n',
    );
  });

  testWidgets(
    'sync shows acknowledged deltas, session totals and missing sizes',
    (tester) async {
      final report = SyncReport()
        ..deltaStats = const DeltaStats(
          logicalBytesChanged: 6,
          newChunkBytes: 3,
          reusedChunkBytes: 3,
          uploadedBytes: 63,
        )
        ..imported = 1
        ..importedStats = const DeltaStats(unavailableBlobs: 1);
      const state = SyncState(
        phase: SyncPhase.idle,
        totalUploadedBytes: 124,
        totalDownloadedBytes: 70,
        totalDelta: DeltaStats(
          logicalBytesChanged: 7,
          newChunkBytes: 4,
          reusedChunkBytes: 3,
        ),
      );
      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          home: Scaffold(
            body: SyncReportCard(report: report, state: state),
          ),
        ),
      );
      expect(find.text('6 B changed · 63 B uploaded'), findsOneWidget);
      expect(find.text('3 B new · 3 B reused'), findsOneWidget);
      expect(
        find.text('This session · 7 B changed · 4 B new · 3 B reused'),
        findsOneWidget,
      );
      expect(
        find.text('Session transfers · 124 B uploaded · 70 B downloaded'),
        findsOneWidget,
      );
      expect(find.textContaining('Blob sizes unavailable'), findsOneWidget);
    },
  );

  testWidgets('sync setup disables Start syncing until the request finishes', (
    tester,
  ) async {
    final repo = FakeCloudRepository(FakeCloudServer());
    await repo.signUp(email: 'owner@example.test', password: 'test-password');
    final sync = _PendingSync();
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          preferencesProvider.overrideWithValue(
            InMemoryAppPreferences(lastWorkspace: '/demo'),
          ),
          cloudRepositoryProvider.overrideWithValue(repo),
          syncControllerProvider.overrideWith(() => sync),
          accountSyncBootstrapProvider.overrideWith((_) async => null),
        ],
        child: const MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          home: SyncPage(),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final button = find.byKey(const Key('link-workspace'));
    await tester.tap(button);
    await tester.pump();
    expect(find.text('Setting up sync…'), findsOneWidget);
    expect(tester.widget<FilledButton>(button).enabled, isFalse);
    sync.pending.complete(WorkspaceKeyPhase.unlocked);
    await tester.pumpAndSettle();
    expect(tester.widget<FilledButton>(button).enabled, isTrue);
  });

  testWidgets('sync offers to link a folder after sign-up', (tester) async {
    final c = await tester.start(AppRoutes.sync);
    expect(find.text('Sync across your devices'), findsOneWidget);
    expect(find.text('Sign in'), findsOneWidget);
    await c
        .read(cloudRepositoryProvider)!
        .signUp(email: 'user@example.com', password: 'test-password');
    await tester.pumpAndSettle();
    expect(find.text('Sync your files'), findsOneWidget);
    expect(find.textContaining('sync automatically'), findsOneWidget);
    expect(find.text('Members'), findsNothing);
    expect(find.text('Import recovery key'), findsNothing);
    expect(
      tester
          .widget<FilledButton>(find.byKey(const Key('link-workspace')))
          .enabled,
      isTrue,
    );
    expect(find.text('user@example.com'), findsOneWidget);
  });

  testWidgets('sign-in automatically connects the selected folder', (
    tester,
  ) async {
    final c = await tester.start(AppRoutes.sync, true);
    final repo = c.read(cloudRepositoryProvider)!;
    await repo.signUp(email: 'auto@example.com', password: 'test-password');
    await tester.pumpAndSettle();
    expect(c.read(linkedWorkspaceProvider), isNotNull);
    expect(find.text('Sync your files'), findsNothing);
    expect(c.read(syncControllerProvider).lastSyncAt, isNotNull);
    expect(find.text('Up to date'), findsOneWidget);
  });

  testWidgets(
    'create a named folder workspace from Files and find it on Sync',
    (tester) async {
      final c = await tester.start(AppRoutes.workspace, true);
      final repo = c.read(cloudRepositoryProvider)! as FakeCloudRepository;
      await repo.signUp(email: 'project@example.test', password: 'password');
      await tester.pumpAndSettle();
      await tester.tapAndSettle(find.text('New workspace from folder'));
      expect(find.text('minak'), findsOneWidget);
      await tester.tapAndSettle(find.text('Create workspace'));
      expect(c.read(workspaceRootProvider), '/projects/minak');
      expect(c.read(workspaceKeyProvider), WorkspaceKeyPhase.unlocked);
      expect(repo.server.workspaceNames.values.single, 'minak');
      expect(repo.server.envelopes, hasLength(1));
      await tester.tapAndSettle(find.byType(PopupMenuButton<String>));
      await tester.tapAndSettle(find.text('Your workspaces'));
      expect(find.text('minak'), findsOneWidget);
      expect(find.text('owner · open here'), findsOneWidget);
    },
  );

  testWidgets('setup, unlock, export and lock gate manual sync', (
    tester,
  ) async {
    final c = await tester.start(AppRoutes.sync);
    await c.read(preferencesProvider).setAutoSync(false);
    final repo = c.read(cloudRepositoryProvider)! as FakeCloudRepository;
    await repo.signUp(email: 'owner@example.test', password: 'test-password');
    await tester.pumpAndSettle();
    expect(c.read(workspaceKeyProvider), WorkspaceKeyPhase.setup);
    expect(find.textContaining('Automatic sync is off'), findsOneWidget);
    await tester.tapAndSettle(find.text('Start syncing'));
    expect(find.text('Link workspace'), findsNothing);
    expect(c.read(workspaceKeyProvider), WorkspaceKeyPhase.unlocked);
    expect(repo.server.envelopes, hasLength(1));
    expect(c.read(syncControllerProvider).phase, SyncPhase.idle);
    expect(find.byKey(const Key('sync-now')), findsOneWidget);
    expect(find.byKey(const Key('recovery-code')), findsNothing);
    expect(find.text('Show recovery key'), findsNothing);
    await tester.tapAndSettle(find.text('Advanced settings'));
    expect(find.textContaining('we can’t recover'), findsOneWidget);
    await tester.tapAndSettle(find.text('Show recovery key'));
    final code = tester
        .widget<SelectableText>(find.byKey(const Key('recovery-code')))
        .data!;
    expect(
      (await WorkspaceKey.recover(
        c.read(linkedWorkspaceProvider)!,
        code,
      )).metadata.generation,
      1,
    );
    await tester.tapAndSettle(find.text('Lock sync'));
    expect(find.byKey(const Key('recovery-code')), findsNothing);
    expect(find.byKey(const Key('sync-now')), findsNothing);
    await c.read(syncControllerProvider.notifier).syncNow();
    expect(repo.server.deviceOwners, isEmpty);
    expect(c.read(syncControllerProvider).phase, SyncPhase.locked);
    expect(
      c.read(workspaceKeyProvider.notifier).exportRecovery,
      throwsA(isA<CoreException>()),
    );
    await tester.tapAndSettle(find.text('Unlock on this device'));
    expect(c.read(workspaceKeyProvider.notifier).exportRecovery(), code);
    await repo.signOut();
    await tester.pumpAndSettle();
    expect(c.read(syncControllerProvider).phase, SyncPhase.signedOut);
    expect(
      c.read(workspaceKeyProvider.notifier).exportRecovery,
      throwsA(isA<CoreException>()),
    );
  });

  testWidgets(
    'joining a workspace requires import and rejects a mismatched key',
    (tester) async {
      final c = await tester.start(AppRoutes.sync);
      await c.read(preferencesProvider).setAutoSync(false);
      final repo = c.read(cloudRepositoryProvider)!;
      await repo.signUp(
        email: 'member@example.test',
        password: 'test-password',
      );
      final ws =
          (await c.read(coreServiceProvider).workspaceInfo()).workspaceId;
      await repo.createWorkspace(id: ws, name: 'Existing');
      await tester.pumpAndSettle();
      // Simulate a legacy, already linked workspace without a device key.
      await c.read(linkedWorkspaceProvider.notifier).set(ws);
      await tester.pumpAndSettle();
      await tester.tapAndSettle(find.text('Unlock on this device'));
      expect(c.read(workspaceKeyProvider), WorkspaceKeyPhase.needsRecovery);
      await tester.tapAndSettle(find.text('Import recovery key'));
      final field = find.byKey(const Key('recovery-input'));
      expect(tester.widget<TextField>(field).obscureText, isTrue);
      await tester.enterText(
        field,
        (await WorkspaceKey.generate('different')).exportRecovery(),
      );
      await tester.tapAndSettle(find.text('Save and unlock'));
      expect(c.read(syncControllerProvider).phase, SyncPhase.locked);
      final code = (await WorkspaceKey.generate(ws)).exportRecovery();
      await tester.enterText(field, code);
      await tester.tapAndSettle(find.text('Save and unlock'));
      expect(c.read(workspaceKeyProvider), WorkspaceKeyPhase.unlocked);
      expect(c.read(workspaceKeyProvider.notifier).exportRecovery(), code);
      expect(field, findsNothing);
    },
  );

  testWidgets('sign-in validates both email and password', (tester) async {
    await tester.start(AppRoutes.signIn);
    await tester.enterText(find.byType(TextFormField).first, 'invalid');
    await tester.enterText(find.byType(TextFormField).last, 'short');
    await tester.tapAndSettle(find.widgetWithText(FilledButton, 'Sign in'));
    expect(find.text('Enter your email'), findsOneWidget);
    expect(find.text('Use at least 8 characters'), findsOneWidget);
  });

  testWidgets('settings shows all sections and local diagnostics', (
    tester,
  ) async {
    await tester.start(AppRoutes.settings);
    for (final label in [
      'Appearance',
      'Workspace',
      'Cloud',
      'Privacy & AI',
      'Diagnostics',
      'Keyboard shortcuts',
    ]) {
      expect(
        find.descendant(of: find.byType(ListView), matching: find.text(label)),
        findsOneWidget,
      );
    }
    for (final text in [
      '/demo',
      'Demo core (in-memory)',
      'test',
      '/logs/crash.log',
    ]) {
      expect(find.text(text), findsOneWidget);
    }
    expect(find.textContaining('App version'), findsOneWidget);
  });

  testWidgets('settings persists opt-ins and verifies history', (tester) async {
    final c = await tester.start(AppRoutes.settings);
    final prefs = c.read(preferencesProvider);
    await tester.tapAndSettle(find.text('Sync automatically'));
    expect(prefs.autoSync, isFalse);
    await tester.tapAndSettle(find.text('Allow AI version review'));
    expect(prefs.aiReviewConsent, isTrue);
    await tester.tapAndSettle(find.text('Verify history integrity'));
    expect(find.textContaining('History verified'), findsOneWidget);
  });
}
