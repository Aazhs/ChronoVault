import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

/// Chooses the workspace directory ChronoVault is allowed to operate in.
abstract class WorkspacePicker {
  /// False on platforms without a usable folder picker (iOS): the app falls
  /// back to its own Documents folder, see [defaultWorkspace].
  bool get canPickFolder;

  /// Shows the system folder picker; null when the user cancels.
  Future<String?> pickFolder();

  /// App-owned workspace (`<Documents>/ChronoVault`), created if missing.
  Future<String> defaultWorkspace();
}

/// Virtual workspace root used by web preview builds (mock core only).
const webDemoWorkspace = '/web-demo/ChronoVault';

class PlatformWorkspacePicker implements WorkspacePicker {
  const PlatformWorkspacePicker();

  @override
  bool get canPickFolder =>
      !kIsWeb && defaultTargetPlatform != TargetPlatform.iOS;

  @override
  Future<String?> pickFolder() {
    // The core needs a filesystem path, so the path-returning API is used
    // deliberately (see docs/app.md, Android storage).
    // ignore: deprecated_member_use
    return FilePicker.getDirectoryPath(dialogTitle: 'Choose workspace folder');
  }

  @override
  Future<String> defaultWorkspace() async {
    // The browser has no filesystem. Web is only a preview target that runs on
    // the in-memory mock core, so a virtual path is enough.
    if (kIsWeb) return webDemoWorkspace;
    final docs = await getApplicationDocumentsDirectory();
    final dir = Directory(p.join(docs.path, 'ChronoVault'));
    await dir.create(recursive: true);
    return dir.path;
  }
}
