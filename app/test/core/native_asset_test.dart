@TestOn('vm')
library;

import 'dart:ffi';
import 'dart:io';

import 'package:chronovault/core/factory/core_factory.dart';
import 'package:chronovault/core/ffi/native_bindings.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('Flutter bundles the full ChronoVault ABI without a path override', () {
    // Exercise the manifest even when CI also supplies CHRONOVAULT_LIB.
    final library = DynamicLibrary.codeAsset(
      'package:chronovault/core/ffi/native_bindings.dart',
    );
    expect(NativeBindings(library).abiVersion(), kSupportedAbiVersion);
    for (final name in [
      'cv_engine_open_workspace_encrypted',
      'cv_blob_info',
      'cv_blob_export',
      'cv_blob_import',
    ]) {
      expect(library.providesSymbol(name), isTrue, reason: name);
    }
  });

  test('native selection cannot silently switch to demo storage', () async {
    final selection = createCoreService();
    addTearDown(selection.service.dispose);
    expect(selection.backend, CoreBackend.native);
    expect(
      () => openNativeLibrary(
        explicitPath: '${Directory.systemTemp.path}/missing-cv-library',
      ),
      throwsArgumentError,
    );
  });
}
