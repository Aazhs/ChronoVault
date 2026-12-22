import 'package:chronovault/app/app.dart';
import 'package:chronovault/app/providers.dart';
import 'package:chronovault/app/router.dart';
import 'package:chronovault/app/routes.dart';
import 'package:chronovault/app/workspace_capture.dart';
import 'package:chronovault/core/contracts/contracts.dart';
import 'package:chronovault/core/core_service.dart';
import 'package:chronovault/core/factory/core_factory.dart';
import 'package:chronovault/core/mock/mock_core_service.dart';
import 'package:chronovault/core/prefs/app_preferences.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

class _CaptureFake extends MockCoreService implements CaptureCore {
  _CaptureFake() : super(seedDemo: false, stepDelay: Duration.zero);
  final calls = <String>[];
  bool fail = false;
  CaptureOptions? options;

  @override
  bool get supportsCapture => true;

  @override
  Future<CaptureStatus> captureStart(CaptureOptions options) async {
    calls.add('start');
    if (fail) throw const CoreException(CoreErrorCode.ioError);
    this.options = options;
    return const CaptureStatus(running: true);
  }

  @override
  Future<CaptureStatus> captureStatus() async {
    calls.add('status');
    return const CaptureStatus(running: true, captured: 2);
  }

  @override
  Future<CaptureStatus> capturePause() async {
    calls.add('pause');
    return const CaptureStatus(running: true, paused: true);
  }

  @override
  Future<CaptureStatus> captureResume() async {
    calls.add('resume');
    return const CaptureStatus(running: true);
  }

  @override
  Future<CaptureStatus> captureStop() async {
    calls.add('stop');
    return const CaptureStatus();
  }
}

void main() {
  late _CaptureFake core;
  late InMemoryAppPreferences prefs;
  late ProviderContainer container;

  Future<void> start(WidgetTester tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(1000, 1500);
    addTearDown(tester.view.reset);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    core = _CaptureFake();
    prefs = InMemoryAppPreferences(onboardingDone: true, lastWorkspace: '/a');
    await prefs.setCapturePreference('/a', CapturePreference.off);
    container = ProviderContainer(
      overrides: [
        preferencesProvider.overrideWithValue(prefs),
        coreSelectionProvider.overrideWithValue(
          CoreSelection(core, CoreBackend.native),
        ),
        stateDirResolverProvider.overrideWithValue(
          (root) async => '$root-state',
        ),
      ],
    );
    addTearDown(core.dispose);
    addTearDown(container.dispose);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: const ChronoVaultApp(),
      ),
    );
    await tester.pumpAndSettle();
    container.read(routerProvider).go(AppRoutes.settings);
    await tester.pumpAndSettle();
    expect(core.calls, isEmpty);
  }

  testWidgets(
    'capture opt-in survives navigation, pauses on mobile and respects manual pause',
    (tester) async {
      await start(tester);
      await tester.tap(find.text('Record external saves'));
      await tester.pumpAndSettle();
      expect(core.calls, ['start']);
      expect(core.options, CaptureOptions.mobile);
      expect(prefs.capturePreference('/a'), CapturePreference.enabled);
      await tester.pump(const Duration(seconds: 3));
      await tester.pump();
      expect(find.textContaining('2 recorded'), findsOneWidget);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      await tester.pump();
      expect(core.calls.last, 'pause');
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pumpAndSettle();
      expect(core.calls.last, 'resume');
      await tester.tap(find.text('Pause capture'));
      await tester.pumpAndSettle();
      expect(prefs.capturePreference('/a'), CapturePreference.paused);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pumpAndSettle();
      expect(core.calls.last, 'pause');
      await tester.tap(find.text('Resume capture'));
      await tester.pumpAndSettle();
      expect(core.calls.last, 'resume');
      container.read(routerProvider).go(AppRoutes.workspace);
      await tester.pumpAndSettle();
      expect(core.calls.last, 'resume');
      await prefs.setCapturePreference('/b', CapturePreference.off);
      await container.read(workspaceRootProvider.notifier).select('/b');
      await tester.pumpAndSettle();
      expect(core.calls.last, 'stop');
      expect(
        container.read(workspaceCaptureProvider).preference,
        CapturePreference.off,
      );
      await container.read(workspaceRootProvider.notifier).select('/a');
      await tester.pumpAndSettle();
      expect(core.calls.last, 'start');
      await container
          .read(workspaceCaptureProvider.notifier)
          .setPreference(CapturePreference.off);
      await tester.pumpAndSettle();
      expect(core.calls.last, 'stop');
    },
  );

  testWidgets(
    'capture startup errors can be retried and disposal stops polling',
    (tester) async {
      await start(tester);
      core.fail = true;
      await tester.tap(find.text('Record external saves'));
      await tester.pumpAndSettle();
      expect(find.textContaining('Couldn’t update capture'), findsOneWidget);
      core.fail = false;
      await tester.tap(find.text('Retry'));
      await tester.pumpAndSettle();
      expect(core.calls, ['start', 'start']);
      await tester.pumpWidget(const SizedBox.shrink());
      container.dispose();
      await tester.pump(const Duration(seconds: 5));
      expect(core.calls, ['start', 'start', 'stop']);
    },
  );
}
