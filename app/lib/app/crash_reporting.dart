import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

/// Crash reporting hook (CV-12). The app installs one reporter at startup;
/// the default writes a local, rotating log that the user can share. A hosted
/// service (Sentry, Crashlytics) can implement this interface later without
/// touching feature code. Reports never include file contents.
abstract class CrashReporter {
  Future<void> record(Object error, StackTrace? stack, {String? context});
}

class LocalLogCrashReporter implements CrashReporter {
  LocalLogCrashReporter({this.maxBytes = 512 * 1024});
  final int maxBytes;
  File? _file;

  Future<File?> _logFile() async {
    if (kIsWeb) return null;
    if (_file != null) return _file;
    try {
      final dir = await getApplicationSupportDirectory();
      _file = File(p.join(dir.path, 'chronovault', 'crash.log'));
      await _file!.parent.create(recursive: true);
    } on Object {
      _file = null;
    }
    return _file;
  }

  /// Location of the log, for the Settings "share diagnostics" entry.
  Future<String?> logPath() async => (await _logFile())?.path;

  @override
  Future<void> record(
    Object error,
    StackTrace? stack, {
    String? context,
  }) async {
    final line =
        '[${DateTime.now().toUtc().toIso8601String()}] '
        '${context ?? 'uncaught'}: $error\n${stack ?? ''}\n';
    debugPrint(line);
    final f = await _logFile();
    if (f == null) return;
    try {
      if (await f.exists() && await f.length() > maxBytes) {
        await f.rename('${f.path}.1');
      }
      await f.writeAsString(line, mode: FileMode.append, flush: true);
    } on Object {
      // Never let crash logging crash the app.
    }
  }
}

/// Installs Flutter, platform and zone error hooks, then runs [body].
void runWithCrashReporting(
  CrashReporter reporter,
  FutureOr<void> Function() body,
) {
  runZonedGuarded(() async {
    WidgetsFlutterBinding.ensureInitialized();
    FlutterError.onError = (details) {
      FlutterError.presentError(details);
      reporter.record(details.exception, details.stack, context: 'flutter');
    };
    PlatformDispatcher.instance.onError = (error, stack) {
      reporter.record(error, stack, context: 'platform');
      return true;
    };
    await body();
  }, (error, stack) => reporter.record(error, stack, context: 'zone'));
}
