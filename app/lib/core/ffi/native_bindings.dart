// Hand-written dart:ffi bindings for core/include/chronovault/chronovault_c.h
// (ABI version 1). Kept by hand because the surface is small and frozen; the
// `ffigen` config in pubspec can regenerate an equivalent file if it grows.
//
// Only lib/core/ffi/ may import dart:ffi. Feature code uses CoreService.
import 'dart:ffi';
import 'dart:io';

import 'package:ffi/ffi.dart';
import 'package:path/path.dart' as p;

final class CvEngine extends Opaque {}

final class CvCancelToken extends Opaque {}

typedef CvProgressNative = Void Function(
  Pointer<Void>,
  Pointer<Utf8>,
  Uint64,
  Uint64,
);

/// The ABI version these bindings were written against.
const int kSupportedAbiVersion = 1;

class NativeBindings {
  NativeBindings(this.library)
    : abiVersion = library.lookupFunction<Int32 Function(), int Function()>(
        'cv_abi_version',
      ),
      stringFree = library
          .lookupFunction<
            Void Function(Pointer<Utf8>),
            void Function(Pointer<Utf8>)
          >('cv_string_free'),
      cancelTokenNew = library
          .lookupFunction<
            Pointer<CvCancelToken> Function(),
            Pointer<CvCancelToken> Function()
          >('cv_cancel_token_new'),
      cancelTokenCancel = library
          .lookupFunction<
            Void Function(Pointer<CvCancelToken>),
            void Function(Pointer<CvCancelToken>)
          >('cv_cancel_token_cancel'),
      cancelTokenFree = library
          .lookupFunction<
            Void Function(Pointer<CvCancelToken>),
            void Function(Pointer<CvCancelToken>)
          >('cv_cancel_token_free'),
      engineOpenWorkspace = library
          .lookupFunction<
            Int32 Function(
              Pointer<Utf8>,
              Pointer<Utf8>,
              Pointer<Utf8>,
              Pointer<Utf8>,
              Pointer<Pointer<CvEngine>>,
              Pointer<Pointer<Utf8>>,
            ),
            int Function(
              Pointer<Utf8>,
              Pointer<Utf8>,
              Pointer<Utf8>,
              Pointer<Utf8>,
              Pointer<Pointer<CvEngine>>,
              Pointer<Pointer<Utf8>>,
            )
          >('cv_engine_open_workspace'),
      engineClose = library
          .lookupFunction<
            Void Function(Pointer<CvEngine>),
            void Function(Pointer<CvEngine>)
          >('cv_engine_close'),
      workspaceInfo = _engineOut(library, 'cv_workspace_info'),
      undo = _engineOut(library, 'cv_undo'),
      redo = _engineOut(library, 'cv_redo'),
      stackState = _engineOut(library, 'cv_stack_state'),
      history = _engineOut(library, 'cv_history'),
      syncPending = _engineOut(library, 'cv_sync_pending'),
      verify = _engineOut(library, 'cv_verify'),
      execute = _engineStrOut(library, 'cv_execute'),
      syncAck = _engineStrOut(library, 'cv_sync_ack'),
      syncImport = _engineStrOut(library, 'cv_sync_import'),
      branchCreate = _engineStrStrOut(library, 'cv_branch_create'),
      compare = _engineStrStrOut(library, 'cv_compare'),
      checkout = library
          .lookupFunction<
            Int32 Function(
              Pointer<CvEngine>,
              Pointer<Utf8>,
              Pointer<CvCancelToken>,
              Pointer<NativeFunction<CvProgressNative>>,
              Pointer<Void>,
              Pointer<Pointer<Utf8>>,
            ),
            int Function(
              Pointer<CvEngine>,
              Pointer<Utf8>,
              Pointer<CvCancelToken>,
              Pointer<NativeFunction<CvProgressNative>>,
              Pointer<Void>,
              Pointer<Pointer<Utf8>>,
            )
          >('cv_checkout'),
      restore = library
          .lookupFunction<
            Int32 Function(
              Pointer<CvEngine>,
              Pointer<Utf8>,
              Pointer<Utf8>,
              Pointer<CvCancelToken>,
              Pointer<NativeFunction<CvProgressNative>>,
              Pointer<Void>,
              Pointer<Pointer<Utf8>>,
            ),
            int Function(
              Pointer<CvEngine>,
              Pointer<Utf8>,
              Pointer<Utf8>,
              Pointer<CvCancelToken>,
              Pointer<NativeFunction<CvProgressNative>>,
              Pointer<Void>,
              Pointer<Pointer<Utf8>>,
            )
          >('cv_restore'),
      snapshot = library
          .lookupFunction<
            Int32 Function(
              Pointer<CvEngine>,
              Pointer<CvCancelToken>,
              Pointer<NativeFunction<CvProgressNative>>,
              Pointer<Void>,
              Pointer<Pointer<Utf8>>,
            ),
            int Function(
              Pointer<CvEngine>,
              Pointer<CvCancelToken>,
              Pointer<NativeFunction<CvProgressNative>>,
              Pointer<Void>,
              Pointer<Pointer<Utf8>>,
            )
          >('cv_snapshot');

  final DynamicLibrary library;
  final int Function() abiVersion;
  final void Function(Pointer<Utf8>) stringFree;
  final Pointer<CvCancelToken> Function() cancelTokenNew;
  final void Function(Pointer<CvCancelToken>) cancelTokenCancel;
  final void Function(Pointer<CvCancelToken>) cancelTokenFree;
  final int Function(
    Pointer<Utf8>,
    Pointer<Utf8>,
    Pointer<Utf8>,
    Pointer<Utf8>,
    Pointer<Pointer<CvEngine>>,
    Pointer<Pointer<Utf8>>,
  )
  engineOpenWorkspace;
  // These symbols were added compatibly within ABI v1.
  bool get hasEncryptedOpen =>
      library.providesSymbol('cv_engine_open_workspace_encrypted');
  late final engineOpenEncrypted = library
      .lookupFunction<
        Int32 Function(
          Pointer<Utf8>,
          Pointer<Utf8>,
          Pointer<Utf8>,
          Pointer<Utf8>,
          Pointer<Uint8>,
          Uint32,
          Pointer<Pointer<CvEngine>>,
          Pointer<Pointer<Utf8>>,
        ),
        int Function(
          Pointer<Utf8>,
          Pointer<Utf8>,
          Pointer<Utf8>,
          Pointer<Utf8>,
          Pointer<Uint8>,
          int,
          Pointer<Pointer<CvEngine>>,
          Pointer<Pointer<Utf8>>,
        )
      >('cv_engine_open_workspace_encrypted');
  late final blobInfo = _engineStrOut(library, 'cv_blob_info');
  late final blobExport = _engineStrOut(library, 'cv_blob_export');
  late final blobImport = _engineStrStrOut(library, 'cv_blob_import');
  final void Function(Pointer<CvEngine>) engineClose;
  final EngineOut workspaceInfo;
  final EngineOut undo;
  final EngineOut redo;
  final EngineOut stackState;
  final EngineOut history;
  final EngineOut syncPending;
  final EngineOut verify;
  final EngineStrOut execute;
  final EngineStrOut syncAck;
  final EngineStrOut syncImport;
  final EngineStrStrOut branchCreate;
  final EngineStrStrOut compare;
  final int Function(
    Pointer<CvEngine>,
    Pointer<Utf8>,
    Pointer<CvCancelToken>,
    Pointer<NativeFunction<CvProgressNative>>,
    Pointer<Void>,
    Pointer<Pointer<Utf8>>,
  )
  checkout;
  final int Function(
    Pointer<CvEngine>,
    Pointer<Utf8>,
    Pointer<Utf8>,
    Pointer<CvCancelToken>,
    Pointer<NativeFunction<CvProgressNative>>,
    Pointer<Void>,
    Pointer<Pointer<Utf8>>,
  )
  restore;
  final int Function(
    Pointer<CvEngine>,
    Pointer<CvCancelToken>,
    Pointer<NativeFunction<CvProgressNative>>,
    Pointer<Void>,
    Pointer<Pointer<Utf8>>,
  )
  snapshot;

  static EngineOut _engineOut(DynamicLibrary l, String name) =>
      l.lookupFunction<
        Int32 Function(Pointer<CvEngine>, Pointer<Pointer<Utf8>>),
        EngineOut
      >(name);

  static EngineStrOut _engineStrOut(DynamicLibrary l, String name) =>
      l.lookupFunction<
        Int32 Function(
          Pointer<CvEngine>,
          Pointer<Utf8>,
          Pointer<Pointer<Utf8>>,
        ),
        EngineStrOut
      >(name);

  static EngineStrStrOut _engineStrStrOut(DynamicLibrary l, String name) =>
      l.lookupFunction<
        Int32 Function(
          Pointer<CvEngine>,
          Pointer<Utf8>,
          Pointer<Utf8>,
          Pointer<Pointer<Utf8>>,
        ),
        EngineStrStrOut
      >(name);
}

typedef EngineOut = int Function(Pointer<CvEngine>, Pointer<Pointer<Utf8>>);
typedef EngineStrOut = int Function(
  Pointer<CvEngine>,
  Pointer<Utf8>,
  Pointer<Pointer<Utf8>>,
);
typedef EngineStrStrOut = int Function(
  Pointer<CvEngine>,
  Pointer<Utf8>,
  Pointer<Utf8>,
  Pointer<Pointer<Utf8>>,
);

/// Platform file name of the shared library built by `core/src/capi`.
String nativeLibraryFileName() {
  if (Platform.isWindows) return 'chronovault.dll';
  if (Platform.isMacOS || Platform.isIOS) return 'libchronovault.dylib';
  return 'libchronovault.so';
}

/// Candidate locations of libchronovault, most specific first:
///  1. [explicitPath] (tests, `--dart-define=CV_LIB_PATH=...`),
///  2. the `CHRONOVAULT_LIB` environment variable (desktop development),
///  3. next to the executable / in the app bundle's Frameworks folder,
///  4. the bare name, resolved by the OS loader (Android jniLibs, rpath).
List<String> nativeLibraryCandidates({String? explicitPath}) {
  final name = nativeLibraryFileName();
  final out = <String>[];
  if (explicitPath != null && explicitPath.isNotEmpty) out.add(explicitPath);
  const define = String.fromEnvironment('CV_LIB_PATH');
  if (define.isNotEmpty) out.add(define);
  final env = Platform.environment['CHRONOVAULT_LIB'];
  if (env != null && env.isNotEmpty) out.add(env);
  try {
    final exeDir = p.dirname(Platform.resolvedExecutable);
    out.add(p.join(exeDir, name));
    if (Platform.isMacOS) {
      out.add(p.normalize(p.join(exeDir, '..', 'Frameworks', name)));
    }
  } on Object {
    // resolvedExecutable can be unavailable in some embedders.
  }
  out.add(name);
  return out;
}

/// Opens the first loadable candidate. Throws [ArgumentError] listing every
/// attempt when none loads.
DynamicLibrary openNativeLibrary({String? explicitPath}) {
  final errors = <String>[];
  for (final candidate in nativeLibraryCandidates(explicitPath: explicitPath)) {
    final isPath = candidate.contains('/') || candidate.contains(r'\');
    if (isPath && !File(candidate).existsSync()) continue;
    try {
      return DynamicLibrary.open(candidate);
    } on Object catch (e) {
      errors.add('$candidate: $e');
    }
  }
  throw ArgumentError(
    'libchronovault not found. Build it with '
    '`cmake --build build --target chronovault` and set CHRONOVAULT_LIB. '
    'Tried: ${errors.isEmpty ? nativeLibraryCandidates(explicitPath: explicitPath).join(', ') : errors.join('; ')}',
  );
}
