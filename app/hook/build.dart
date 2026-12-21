import 'dart:io';

import 'package:code_assets/code_assets.dart';
import 'package:hooks/hooks.dart';

/// Flutter invokes this once per target architecture and handles framework
/// creation, universal binaries, code signing and Android ABI directories.
Future<void> main(List<String> args) => build(args, (input, output) async {
  if (!input.config.buildCodeAssets) return;
  final config = input.config.code;
  final root = input.packageRoot.resolve('../');
  final out = input.outputDirectory;
  output.dependencies.add(root.resolve('CMakeLists.txt'));
  for (final folder in ['core/include', 'core/src', 'core/third_party']) {
    await for (final file in Directory.fromUri(
      root.resolve(folder),
    ).list(recursive: true, followLinks: false)) {
      if (file is File) output.dependencies.add(file.uri);
    }
  }

  await cmake([
    '-S',
    root.toFilePath(),
    '-B',
    out.toFilePath(),
    '-DCMAKE_BUILD_TYPE=Release',
    '-DCV_BUILD_CLI=OFF',
    '-DCV_BUILD_TESTS=OFF',
    '-DCV_BUILD_BENCHMARKS=OFF',
    '-DCV_BUNDLE_LIBRARY=ON',
    ...targetOptions(config),
  ]);
  await cmake([
    '--build',
    out.toFilePath(),
    '--config',
    'Release',
    '--target',
    'chronovault',
    '--parallel',
    '3',
  ]);
  final name = switch (config.targetOS) {
    OS.windows => 'chronovault.dll',
    OS.macOS || OS.iOS => 'libchronovault.dylib',
    _ => 'libchronovault.so',
  };
  output.assets.code.add(
    CodeAsset(
      package: input.packageName,
      name: 'core/ffi/native_bindings.dart',
      file: out.resolve('bin/$name'),
      linkMode: DynamicLoadingBundled(),
    ),
  );
});

List<String> targetOptions(CodeConfig config) {
  final arch = config.targetArchitecture;
  switch (config.targetOS) {
    case OS.android:
      // Flutter supplies <ndk>/toolchains/llvm/prebuilt/<host>/bin/clang.
      final compiler = config.cCompiler?.compiler;
      if (compiler == null) throw StateError('Install the Android SDK NDK');
      final toolchain = compiler.resolve(
        '../../../../../build/cmake/android.toolchain.cmake',
      );
      final abi = switch (arch) {
        Architecture.arm => 'armeabi-v7a',
        Architecture.arm64 => 'arm64-v8a',
        Architecture.x64 => 'x86_64',
        _ => throw UnsupportedError('Android $arch'),
      };
      return [
        '-DCMAKE_TOOLCHAIN_FILE=${toolchain.toFilePath()}',
        '-DANDROID_ABI=$abi',
        '-DANDROID_PLATFORM=android-${config.android.targetNdkApi}',
        '-DANDROID_STL=c++_static',
      ];
    case OS.macOS:
    case OS.iOS:
      final ios = config.targetOS == OS.iOS;
      final version = ios
          ? config.iOS.deploymentVersion
          : config.macOS.deploymentVersion;
      return [
        if (ios) '-DCMAKE_SYSTEM_NAME=iOS',
        if (ios) '-DCMAKE_OSX_SYSROOT=${config.iOS.targetSdk.type}',
        '-DCMAKE_OSX_ARCHITECTURES=${arch == Architecture.arm64 ? "arm64" : "x86_64"}',
        '-DCMAKE_OSX_DEPLOYMENT_TARGET=${version.major}.${version.minor}.${version.patch}',
      ];
    case OS.windows:
      return ['-A', arch == Architecture.arm64 ? 'ARM64' : 'x64'];
    case OS.linux:
      return [];
    default:
      throw UnsupportedError('ChronoVault on ${config.targetOS}');
  }
}

Future<void> cmake(List<String> args) async {
  final result = await Process.run('cmake', args);
  if (result.exitCode != 0) {
    throw ProcessException(
      'cmake',
      args,
      '${result.stdout}\n${result.stderr}',
      result.exitCode,
    );
  }
}
