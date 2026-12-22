import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/contracts/contracts.dart';
import '../core/core_service.dart';
import '../core/prefs/app_preferences.dart';
import 'providers.dart';

class WorkspaceCaptureState {
  const WorkspaceCaptureState({
    this.available = false,
    this.preference = CapturePreference.off,
    this.status = const CaptureStatus(),
    this.failed = false,
  });
  final bool available;
  final CapturePreference preference;
  final CaptureStatus status;
  final bool failed;
}

/// The native engine owns the watcher, path checks, debounce and ignore rules.
/// This controller only issues commands for the current open engine session.
class WorkspaceCaptureController extends Notifier<WorkspaceCaptureState> {
  _Session? _session;

  @override
  WorkspaceCaptureState build() {
    final root = ref.watch(workspaceRootProvider);
    if (root == null) return const WorkspaceCaptureState();
    final prefs = ref.watch(preferencesProvider);
    final preference = prefs.capturePreference(root);
    final ready = ref.watch(coreSessionProvider);
    final service = ref.watch(coreServiceProvider);
    if (ready.isLoading ||
        ready.value != true ||
        service is! CaptureCore ||
        !service.supportsCapture) {
      return WorkspaceCaptureState(preference: preference);
    }
    final session = _Session(
      service,
      root,
      prefs,
      preference,
      (value) => state = value,
    );
    _session = session;
    ref.onDispose(() {
      _session = null;
      session.dispose();
    });
    if (preference == CapturePreference.enabled) unawaited(session.update());
    return session.view;
  }

  Future<void> setPreference(CapturePreference value) async {
    await _session?.update(preference: value);
  }

  Future<void> retry() async {
    await _session?.update();
  }
}

final workspaceCaptureProvider =
    NotifierProvider<WorkspaceCaptureController, WorkspaceCaptureState>(
      WorkspaceCaptureController.new,
    );

/// Serialize commands so an in-flight status check cannot undo a later pause.
/// The lifecycle pause never replaces the user's persisted pause preference.
class _Session {
  _Session(this.core, this.root, this.prefs, this.preference, this.publish) {
    _foreground = _active(WidgetsBinding.instance.lifecycleState);
    _listener = AppLifecycleListener(
      onStateChange: (state) {
        final active = _active(state);
        if (_foreground == active) return;
        _foreground = active;
        if (preference == CapturePreference.enabled) unawaited(update());
      },
    );
  }

  final CaptureCore core;
  final String root;
  final AppPreferences prefs;
  final ValueChanged<WorkspaceCaptureState> publish;
  CapturePreference preference;
  late final AppLifecycleListener _listener;
  final _mobile =
      defaultTargetPlatform == TargetPlatform.android ||
      defaultTargetPlatform == TargetPlatform.iOS;
  late bool _foreground;
  bool _disposed = false;
  bool _failed = false;
  bool _started = false;
  CaptureStatus _status = const CaptureStatus();
  Timer? _timer;
  Future<void> _tail = Future.value();

  // A desktop user may minimize ChronoVault while working in an editor.
  bool _active(AppLifecycleState? state) =>
      state == null ||
      state == AppLifecycleState.resumed ||
      (!_mobile &&
          (state == AppLifecycleState.inactive ||
              state == AppLifecycleState.hidden));

  WorkspaceCaptureState get view => WorkspaceCaptureState(
    available: true,
    preference: preference,
    status: _status,
    failed: _failed,
  );

  Future<void> update({CapturePreference? preference}) {
    _timer?.cancel();
    return _tail = _tail.then((_) async {
      if (_disposed) return;
      final previous = view;
      try {
        if (preference != null) {
          await prefs.setCapturePreference(root, preference);
          if (_disposed) return;
          this.preference = preference;
        }
        final shouldRun =
            this.preference == CapturePreference.enabled && _foreground;
        if (this.preference == CapturePreference.off) {
          if (_started) await core.captureStop();
          _started = false;
          _status = const CaptureStatus();
        } else if (!shouldRun) {
          if (_started && !_status.paused) _status = await core.capturePause();
        } else if (!_started) {
          _started = true;
          try {
            _status = await core.captureStart(
              _mobile ? CaptureOptions.mobile : const CaptureOptions(),
            );
          } on Object {
            _started = false;
            rethrow;
          }
        } else if (_status.paused) {
          _status = await core.captureResume();
        } else {
          _status = await core.captureStatus();
        }
        _failed = false;
      } on Object {
        _failed = true;
      }
      if (_disposed) return;
      _timer?.cancel();
      if (_started && _foreground && !_status.paused) {
        _timer = Timer(Duration(seconds: _mobile ? 3 : 1), update);
      }
      if (previous.status != _status ||
          previous.preference != this.preference ||
          previous.failed != _failed) {
        publish(view);
      }
    });
  }

  void dispose() {
    _disposed = true;
    _timer?.cancel();
    _listener.dispose();
    if (_started) unawaited(_stop());
  }

  Future<void> _stop() async {
    try {
      await core.captureStop();
    } on Object {
      // Workspace close also stops and joins the worker.
    }
  }
}
