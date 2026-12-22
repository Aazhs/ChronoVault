# Build and run ChronoVault

To use a published build, start with the [user guide](user-guide.md) or [installation instructions](releases.md).

For implementation details, see the [Flutter app](app.md), [Supabase schema](supabase.md), [file operations](core/ops.md), [history](core/graph.md), [snapshots](core/snapshot.md) and [sync engine](core/sync.md).

## How the app runs

- **The app runs on the real C++ core** through Dart FFI. Flutter [builds and packages the library](releases.md) automatically. Use `--dart-define=CV_CORE=mock` for an in-memory demo. Settings → Diagnostics shows which one is running.
- **Cloud access** defaults to the production Supabase project. Use a local project for development or turn off cloud access with `--dart-define=CV_CLOUD=off`. Sign in from the Sync tab.
- **The C++ core works on its own** and is fully testable from the command line (`cv` CLI, see [cli.md](cli.md)).

## 1. Prerequisites

| Tool | Needed for | Install (macOS) |
|------|------------|-----------------|
| CMake ≥ 3.24 and a C++20 compiler (Clang 15+, GCC 12+, MSVC 2022) | C++ core | `brew install cmake`, plus Xcode Command Line Tools |
| Flutter 3.50.3 (Dart 3.14.3) | App | <https://docs.flutter.dev/get-started/install> or `brew install --cask flutter` |
| Xcode (full app, not just Command Line Tools) and CocoaPods | Running on macOS or iOS | App Store, then `sudo xcode-select -s /Applications/Xcode.app` and `brew install cocoapods` |
| Android Studio with the Android SDK | Running on Android | <https://developer.android.com/studio> |
| Visual Studio 2022 with the "Desktop development with C++" workload | Running on Windows | – |
| PostgreSQL 17 | SQL tests without Docker | `brew install postgresql@17` |
| Supabase CLI and Docker | Optional: full local Supabase stack | `brew install supabase/tap/supabase` and Docker Desktop |

Run `flutter doctor` afterwards. It tells you exactly what's still missing for each platform.

## 2. C++ core

From the repo root:

```sh
cmake -S . -B build -DCV_WARNINGS_AS_ERRORS=ON -DCMAKE_BUILD_TYPE=Release
cmake --build build -j
ctest --test-dir build --output-on-failure
```

Expect 19 tests to pass: 18 test executables plus `cli_e2e`, which drives the real `cv` binary.
The build also produces `build/bin/libchronovault` (the shared library Flutter loads) and
`build/bin/cv` (CLI, see `docs/cli.md`).

Useful variations:

```sh
# Debug build with AddressSanitizer and UBSan (this is what caught the dangling-reference bugs)
cmake -S . -B build-asan -DCMAKE_BUILD_TYPE=Debug -DCV_SANITIZE=ON
cmake --build build-asan -j && ctest --test-dir build-asan

# Run only one module's tests
ctest --test-dir build -R sync      # or ops / graph / snapshot / foundation / workspace / capi / cli

# Build a single module
cmake --build build --target cv_graph
```

Editor support: `ln -sf build/compile_commands.json compile_commands.json` (the link is gitignored).

## 3. Flutter app

```sh
cd app
flutter pub get
flutter analyze        # expect: No issues found!
flutter test           # expect: All tests passed!
```

Run it on a platform you have the toolchain for:

```sh
flutter devices                 # lists available targets
flutter run -d macos            # needs full Xcode + CocoaPods
flutter run -d linux            # needs GTK 3 and libsecret development headers
flutter run -d windows          # on a Windows machine
flutter run -d <android-id>     # an emulator or device from `flutter devices`
flutter run -d <ios-sim-id>     # open -a Simulator first; needs Xcode
```

On first launch, select **Get started** for the app folder or **Choose another folder** where supported. Check **Settings → Diagnostics** for the active core. Use a temporary folder to test [external saves and recovery](user-guide.md#find-and-change-files).

Hot reload: press `r` in the `flutter run` terminal. Press `R` for a hot restart.

### Run a demo without cloud access

From `app/`, use an installed Flutter target such as macOS.

```sh
flutter run -d macos --dart-define=CV_CORE=mock --dart-define=CV_CLOUD=off
```

The demo keeps its sample data in memory. Use a native build with the default core to test real files, persistence and external saves.

## 4. Supabase

SQL tests with only PostgreSQL installed. The script starts and stops its own temporary cluster:

```sh
CV_START_TEMP_CLUSTER=1 bash supabase/tests/run_local.sh   # expect: RESULT: PASS
```

Against an existing Postgres server: `PGHOST=localhost PGPORT=5432 PGUSER=postgres bash supabase/tests/run_local.sh`.

A full local Supabase stack needs Docker and the Supabase CLI:

```sh
supabase start          # prints the API URL and anon key
supabase db reset       # applies migrations/ then seed.sql
```

Pass your local API URL and publishable or anon key to Flutter at build time. The app reads Dart defines directly. Copying values into a `.env` file alone has no effect.

```sh
# From app/, with both shell variables set to the local project's values
flutter run --dart-define=SUPABASE_URL="$SUPABASE_URL" \
  --dart-define=SUPABASE_ANON_KEY="$SUPABASE_ANON_KEY"
```

Use a URL reachable from the target device. Keep service-role and AI provider keys out of client builds. See [cloud setup and verification](cloud.md).

`supabase/tests/stubs/supabase_stubs.sql` is test-only. Never apply it to a real project.

## 5. Everything at once (pre-PR check)

```sh
cmake -S . -B build -DCV_WARNINGS_AS_ERRORS=ON && cmake --build build -j && ctest --test-dir build \
  && (cd app && flutter analyze && flutter test) \
  && CV_START_TEMP_CLUSTER=1 bash supabase/tests/run_local.sh
```

## 6. Repository layout

```
core/          C++20 core: include/chronovault (public headers), src/<module>, tests/<module>
contracts/     Frozen JSON schema, error codes, fixtures shared by C++, Dart and SQL
app/           Flutter app (lib/app shell, lib/core contracts + CoreService, lib/features/*)
supabase/      Migrations, RLS, RPCs, seed and SQL tests
docs/          This guide and per-module documentation
tasks.md       Plan, status table and add-on backlog
```

## 7. Troubleshooting

- **`xcodebuild requires Xcode, but active developer directory ... CommandLineTools`:** install full Xcode, then run `sudo xcode-select -s /Applications/Xcode.app/Contents/Developer`.
- **`flutter devices` shows nothing:** run `flutter doctor -v`, then start an emulator with `flutter emulators --launch <id>` or open the iOS Simulator.
- **CMake configure fails in a module:** each module under `core/src/<module>/CMakeLists.txt` is added automatically, and a missing source file breaks configuration for everything. Build a single target with `--target` to isolate the problem.
- **Port 54329 in use during SQL tests:** another temporary cluster is still running. Stop it with `pg_ctl -D <dir> stop`, or set `PGPORT` to a free port.
