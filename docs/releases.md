# ChronoVault native builds and release artifacts

Run **Actions → ChronoVault release builds → Run workflow**, or push a
`v*` tag. The workflow uses read-only repository access. It uploads Actions
artifacts without publishing a GitHub Release or deploying Supabase.

The first matrix runs CMake, CTest, Flutter analysis, offline Flutter tests
and packaging tests on Ubuntu, macOS and Windows. Linux also uploads a
benchmark CSV. Once those checks pass, five independent packaging jobs upload
`chronovault-app-<target>-<commit>` and `chronovault-core-<target>-<commit>`.
Download and unpack the Actions artifact to get the files below. The core ZIP
contains the C header and the same library or framework shipped in the app.

| Target | Application download | Native asset in the application |
|---|---|---|
| `linux-x64` | tar.gz of the complete Flutter bundle | `chronovault/lib/libchronovault.so` |
| `macos-universal` | zipped `chronovault.app` for Apple Silicon and Intel | `Contents/Frameworks/chronovault.framework/chronovault` |
| `windows-x64` | ZIP of the Release directory | `chronovault.dll` beside `chronovault.exe` |
| `android-debug-signed` | separate release APKs for armeabi-v7a, arm64-v8a and x86_64 | `lib/<abi>/libchronovault.so` in each APK |
| `ios-arm64-unsigned` | zipped device build of `Runner.app` | `Frameworks/chronovault.framework/chronovault` |

## Local builds

Use the complete repository checkout. Install Python 3.10+, Flutter 3.50.3
(Dart 3.14.3), CMake 3.24+ on PATH and a C11/C++20 toolchain. Run `flutter doctor -v`
to check the SDKs for your target.

- **Linux** uses Ubuntu 24.04, Clang, Ninja, pkg-config, libgtk-3-dev and
  libsecret-1-dev. Run the extracted `chronovault/chronovault` with its data
  and lib directories intact. The runtime needs GTK 3, libsecret and a keyring.
- **Windows** uses Visual Studio 2022 with Desktop development with C++.
  Enable Developer Mode for Flutter plugin symlinks. Keep the DLLs and data
  directory beside the executable. Install the x64 Visual C++ runtime.
- **Apple** needs full Xcode with the target SDK and CocoaPods for plugins
  that need it. Use Flutter's default universal macOS setting. If previously
  disabled, restore it with `flutter config --no-enable-macos-arm64-only`.
- **Android** uses JDK 17, the Android SDK and accepted SDK licenses.
  The JNI plugin also uses an SDK-managed CMake alongside the CMake on PATH.
  Run `sdkmanager "platforms;android-35" "platforms;android-36" "build-tools;36.0.0" "cmake;3.22.1" "ndk;28.2.13676358"`. Set
  `ANDROID_NDK_HOME` to that NDK to check dynamic exports with `llvm-nm`,
  as in CI. Without this variable, the script checks the symbol names in
  each packaged library.

From the repository root, choose the command for your target host.

```sh
python3 scripts/release.py linux-x64
python3 scripts/release.py macos-universal
python scripts/release.py windows-x64
python3 scripts/release.py android-debug-signed
python3 scripts/release.py ios-arm64-unsigned
```

Output goes to `build/release/<target>/`. Append `--package-only` to check
and repackage an existing matching Flutter release build. The script opens
each finished archive and checks the expected executable and core paths.
It loads desktop libraries to check ABI 1, inspects each Apple CPU slice
and checks each APK's ELF architecture and Flutter asset mapping. The required symbols come from the
public C header and include encrypted workspace open and blob transfer.
Run `python3 -B -m unittest discover -s scripts -p test_release.py` for
negative tests of these checks.

## Native loading and signing

Flutter invokes [the build hook](../app/hook/build.dart) once per architecture
for native builds and tests. It builds only the CMake `chronovault` target
with `CV_BUNDLE_LIBRARY=ON`, using Flutter's SDK and deployment settings.
Flutter copies the code asset into the desktop bundle, wraps Apple binaries
in frameworks and stages Android libraries under the corresponding ABI.
The core links the vendored Monocypher target statically on every platform.
The Android build also links the C++ runtime statically. Dart uses the generated
asset manifest in both the UI and worker isolates. A missing asset, missing
symbol or ABI mismatch fails native initialization. Web previews and explicit
`--dart-define=CV_CORE=mock` demos use memory storage. For a smoke test, check
**Settings → Diagnostics → Native core**, then reopen a temporary workspace
and verify a recorded edit survives a restart.

These downloads are development artifacts. Windows has no Authenticode
signature. macOS uses local ad hoc signing and has no notarization.
Android uses Gradle's debug key for release-mode test installs. Keys may
differ between jobs. Use a persistent production keystore and a release
signing configuration before distribution.

The iOS job runs `flutter build ios --release --no-codesign`. The ZIP
cannot be installed directly or submitted to the store. On a trusted Mac,
configure the Runner bundle ID, Apple team, signing identity, provisioning
profile and required entitlements in Xcode. From `app/`, run
`flutter build ipa --release` and validate the signed archive in Organizer.
Signing credentials stay outside this workflow.

## Performance and cancellation

```sh
cmake -S . -B build -DCMAKE_BUILD_TYPE=Release -DCV_BUILD_BENCHMARKS=ON
cmake --build build --config Release --target cv_bench --parallel 3
build/bin/cv_bench 2000
```

On Visual Studio use `build/bin/Release/cv_bench.exe 2000`. The benchmark
times 100,000 stack pushes and pops, 100,000 graph insertions, a root-to-tip
query, then adoption, snapshot, reopen and head replay in a temporary
workspace. The argument sets the file count. Each file contains 1 KiB plus
its decimal index. File generation and cleanup are outside the measurements.

One arm64 macOS Release run with 2,000 files took 1,318 ms to adopt them,
138 ms to snapshot, 73 ms to reopen and 0.9 ms to replay the head. Initial
import dominated this run. Compare repeated runs on the same hardware and
filesystem. CI reports the timings without enforcing thresholds.

The existing C ABI and Dart cancellation tokens cover checkout, snapshot
and restore. Local enumeration checks cancellation between directory entries
and reports scan progress every 128 files with total zero while counting.
Checkout and restore also check during history replay. Cancellation remains
cooperative. An individual file read may finish first, and initial workspace
adoption via the open call has no cancellation parameter.
