@TestOn('vm')
library;

import 'dart:async';
import 'dart:io';

import 'package:chronovault/app/providers.dart';
import 'package:chronovault/app/workspace_capture.dart';
import 'package:chronovault/core/contracts/contracts.dart';
import 'package:chronovault/core/ffi/ffi_core_service.dart';
import 'package:chronovault/core/prefs/app_preferences.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'external save reaches Stacks, History and pending sync while hidden',
    () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
      binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      addTearDown(() {
        binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
        debugDefaultTargetPlatformOverride = null;
      });

      final temp = await Directory.systemTemp.createTemp('cv_capture_');
      addTearDown(() => temp.delete(recursive: true));
      final root = p.join(temp.path, 'minak');
      File save(String path, String text) {
        final file = File(p.join(root, path));
        file.parent.createSync(recursive: true);
        return file..writeAsStringSync(text);
      }

      final source = save('lib/main.dart', 'before');
      save('app/.dart_tool/package_config.json', 'metadata');
      save('.git/HEAD', 'ref');
      save('build-debug/artifact', 'generated');
      final core = FfiCoreService();
      addTearDown(core.dispose);
      final container = ProviderContainer(
        overrides: [
          coreServiceProvider.overrideWithValue(core),
          preferencesProvider.overrideWithValue(
            InMemoryAppPreferences(lastWorkspace: root),
          ),
          stateDirResolverProvider.overrideWithValue(
            (_) async => p.join(temp.path, 'state'),
          ),
        ],
      );
      addTearDown(container.dispose);
      // Finish the asynchronous close before Riverpod disposes the session.
      addTearDown(core.close);
      final started = Completer<void>();
      container.listen(workspaceCaptureProvider, (_, next) {
        if (next.status.running && !started.isCompleted) started.complete();
      });
      await started.future.timeout(const Duration(seconds: 10));
      expect((await core.listFiles()).single.path, 'lib/main.dart');
      expect((await core.syncPending()).single.operation.path, 'lib/main.dart');
      expect(
        (await container.read(historyProvider.future)).versions,
        hasLength(2),
      );
      expect((await container.read(stackStateProvider.future)).undo, isEmpty);

      final edit = Completer<OperationSummary>();
      container.listen(stackStateProvider, (_, next) {
        if (!edit.isCompleted && next.value?.canUndo == true) {
          edit.complete(next.requireValue.undo.single);
        }
      });
      binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      save('app/build/output', 'generated');
      save('node_modules/pkg/index.js', 'generated');
      source.writeAsStringSync('edited outside ChronoVault');

      final top = await edit.future.timeout(const Duration(seconds: 10));
      expect(top.path, 'lib/main.dart');
      expect(top.kind, OperationKind.edit);
      final history = await container.read(historyProvider.future);
      expect(history.versionById(history.head)!.operationId, top.id);
      final queue = await core.syncPending();
      expect(queue, hasLength(2));
      expect(queue.last.operation.id, top.id);
      await core.undo();
      expect(source.readAsStringSync(), 'before');
    },
  );
}
