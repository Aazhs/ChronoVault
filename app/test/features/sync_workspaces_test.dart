import 'dart:async';
import 'dart:io';

import 'package:chronovault/app/providers.dart';
import 'package:chronovault/cloud/cloud_providers.dart';
import 'package:chronovault/cloud/fake_cloud_repository.dart';
import 'package:chronovault/core/prefs/app_preferences.dart';
import 'package:chronovault/features/onboarding/workspace_picker.dart';
import 'package:chronovault/features/sync/sync_page.dart';
import 'package:chronovault/l10n/app_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;

class _Picker implements WorkspacePicker {
  _Picker(this.root);
  final String root;
  int picks = 0;
  @override
  bool get canPickFolder => true;
  @override
  Future<String> defaultWorkspace() async => root;
  @override
  Future<String> pickFolder() async {
    picks++;
    return '/picked';
  }
}

class _Sync extends SyncController {
  var opened = Completer<(String?, String)>();
  @override
  SyncState build() => const SyncState(phase: SyncPhase.notLinked);
  @override
  Future<WorkspaceKeyPhase> connectAccountFolder(
    String folder, {
    String? workspaceId,
  }) async {
    opened.complete((workspaceId, folder));
    return WorkspaceKeyPhase.unlocked;
  }
}

void main() {
  for (final platform in [TargetPlatform.android, TargetPlatform.macOS]) {
    testWidgets('refresh and open workspaces on $platform', (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(320, 640);
      addTearDown(tester.view.reset);
      final temp = Directory.systemTemp.createTempSync();
      addTearDown(() => temp.deleteSync(recursive: true));
      final picker = _Picker(
        (Directory(p.join(temp.path, 'ChronoVault'))..createSync()).path,
      );
      final prefs = InMemoryAppPreferences(lastWorkspace: '/other');
      await prefs.setLinkedWorkspaceId(picker.root, 'old');
      final repo = FakeCloudRepository(FakeCloudServer());
      final email = '${'project' * 8}@example.test';
      await repo.signUp(email: email, password: 'test-password');
      await repo.createWorkspace(id: 'old', name: 'Original');
      final sync = _Sync();
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            preferencesProvider.overrideWithValue(prefs),
            workspacePickerProvider.overrideWithValue(picker),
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
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await repo.createWorkspace(id: 'a', name: 'Desktop');
      await tester.pump(const Duration(seconds: 31));
      await tester.pumpAndSettle();
      expect(find.text('Desktop'), findsOneWidget);
      await repo.createWorkspace(id: 'b', name: 'Desktop');
      expect(find.text('Desktop'), findsOneWidget);
      expect(tester.widget<Text>(find.text(email)).maxLines, 1);
      expect(tester.widget<Text>(find.textContaining('Device: ')).maxLines, 1);
      final refresh = find.byTooltip('Refresh workspaces');
      expect(refresh.hitTestable(), findsOneWidget);
      await tester.tap(refresh);
      await tester.pumpAndSettle();
      expect(find.text('Desktop'), findsNWidgets(2));
      Future<String> open(String id) async {
        final button = find.byKey(ValueKey('open-workspace-$id'));
        await tester.ensureVisible(button);
        await tester.pumpAndSettle();
        sync.opened = Completer();
        await tester.tap(button);
        await tester.pump();
        for (var i = 0; i < 100 && !sync.opened.isCompleted; i++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 10)),
          );
          await tester.pump();
        }
        expect(sync.opened.isCompleted, isTrue);
        final result = await sync.opened.future;
        await tester.pumpAndSettle();
        expect(result.$1, id);
        return result.$2;
      }

      final a = await open('a');
      if (platform == TargetPlatform.macOS) {
        expect(a, '/picked');
        expect(picker.picks, 1);
        return;
      }
      final file = File(p.join(a, 'local.txt'))..writeAsStringSync('keep');
      final b = await open('b');
      expect(Directory(b).existsSync(), isTrue);
      expect(p.dirname(b), temp.path);
      expect(b, isNot(a));
      expect(await open('old'), picker.root);
      expect(await open('a'), a);
      expect(file.readAsStringSync(), 'keep');
      expect(picker.picks, 0);
    }, variant: TargetPlatformVariant.only(platform));
  }
}
