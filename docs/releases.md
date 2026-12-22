# ChronoVault downloads and updates

Use the [latest stable release](https://github.com/Aazhs/ChronoVault/releases/latest).
Choose **Watch → Custom → Releases** on GitHub for automatic notifications.
Open the release page and select the asset for your device. The automatic
source archives are for developers. You do not need Flutter or a compiler.

Before updating, save work, back up your workspaces and recovery material,
and quit ChronoVault. Keep workspace data outside the application directory.
Compare the file's SHA-256 digest with the matching line in `SHA256SUMS`.
Use `sha256sum FILE` on Linux, `shasum -a 256 FILE` on macOS or
`Get-FileHash FILE -Algorithm SHA256` in PowerShell. Stop if it differs.
These hashes detect corruption. They cannot authenticate a compromised release.

| Device | Download and installation |
|---|---|
| Linux x64 | Extract `chronovault-linux-x64.tar.gz` into a new directory. Run `chronovault/chronovault` and update any shortcut. Keep the lib and data folders intact. Requires GTK 3, libsecret and a keyring. |
| Windows x64 | Extract all of `chronovault-windows-x64.zip` into a new folder. Run `chronovault.exe` there and update any shortcut. Requires the x64 Visual C++ runtime. |
| Apple Silicon or Intel Mac | Unzip `chronovault-macos-universal.zip` in Finder. Replace the old app in Applications with the complete `chronovault.app`. |
| Android | Open `chronovault-android-arm64-v8a.apk` on most modern phones. Use `armeabi-v7a` for 32-bit ARM or `x86_64` for Intel devices. Keep the same ABI and distribution channel. Confirm **Update** in the system installer. |
| iPhone or iPad | Use **Update** in TestFlight or the App Store if enrolled in a separately signed distribution. There is no installable iOS download on GitHub. |

Windows lacks Authenticode signing and macOS uses ad hoc signing without
notarization. System security policy may block these apps. Do not disable
platform protections to install an update. If Android rejects an update,
keep your existing installation and check its version and signer. Uninstalling
a debug build to switch keys can erase local data and credentials. Verify your
backups and recovery access before migrating. After any update, reopen a
workspace and confirm your history is available.

The Android release certificate from v1.0.5 onward has SHA-256 fingerprint
`eab4c1ead5665447060aa6c95e2005e52e0645d8331943542fd7ae5ff667723d`.
The workflow verifies it for every public APK. Android may reject updates
from earlier debug builds because they used temporary signing keys.

## Update discovery

Open **Settings → Diagnostics** to check for updates. The version row checks when it opens. Use the refresh icon to retry. If a newer build is available, select **Open release**, download the package for your platform and confirm installation. See the [user guide](user-guide.md) for a quick sync check after updating.

The [update service](../app/lib/app/app_update.dart) compares the running version with the latest stable GitHub release. It checks for a matching platform asset when the API returns metadata. If the API returns an HTTP error, the service tries the public release page, where users should verify that their package is available. iOS requires a separately signed distribution. The release workflow passes the version without the leading `v` via `--dart-define=CV_VERSION`.

## Publishing

Push a new **vX.Y.Z** tag for a stable release or **vX.Y.Z-rc.1** for a
prerelease. Use increasing versions and protect the `v*` tag namespace so
only trusted maintainers can run tagged code with signing credentials.
The numeric tag sets Flutter's build name. The release workflow run number
plus one sets the build number. Preserve that counter for Android upgrades.
**Actions → ChronoVault release builds → Run workflow** tests and packages
the checkout without signing Android updates or publishing a release.

After all tests and packaging jobs pass, the tag-only publish job gets
repository contents write access. It checks the set of downloads, adds
`SHA256SUMS` and installation notes, uploads to a draft, then publishes.
Preview tags are marked as prereleases. A failed upload can leave a draft.
Inspect and remove that incomplete draft before retrying. Published assets
are never overwritten by this workflow. Use a new version for corrections.
No release step deploys Supabase.

For Android, configure these four Actions secrets together. Keep an offline
backup of the signing key and reuse it on every release.

- `ANDROID_KEYSTORE_BASE64` holds the base64-encoded production keystore.
- `ANDROID_KEY_ALIAS` identifies the signing key.
- `ANDROID_STORE_PASSWORD` and `ANDROID_KEY_PASSWORD` unlock the store and key.

The tagged Android job re-signs the checked release APKs with Android SDK
`apksigner` and verifies every signature. Compare the printed certificate
fingerprint against the expected signing identity when setting up releases.
Partial configuration or a signing failure stops publication. With all four
secrets absent, only desktop downloads are published.

## Developer artifacts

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
Run `python3 -B -m unittest discover -s scripts -p 'test_release*.py'` for
archive and publication tests with Python 3.12.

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

Local Android builds and the debug-signed APKs in Actions use Gradle's
debug key. Keys may differ between jobs. Keep these builds for testing.
The public APKs use the separate signing step described above.

The iOS job runs `flutter build ios --release --no-codesign`. The ZIP
cannot be installed directly or submitted to the store. On a trusted Mac,
configure the Runner bundle ID, Apple team, signing identity, provisioning
profile and required entitlements in Xcode. From `app/`, run
`flutter build ipa --release` and validate the signed archive in Organizer.
Apple signing credentials stay outside this workflow.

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
