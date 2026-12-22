# ChronoVault

ChronoVault is a fast, cross-platform, Git-like file recovery and version-control application for Linux, Windows, macOS, iPhone, and Android.

It records file operations, supports undo and redo, preserves branching version histories, and synchronizes through Supabase. The [native blob API](docs/core/workspace.md#blob-transfer-through-abi-v1) supports encrypted content. Flutter encrypts file contents and paths before upload. Routing metadata such as device and workspace IDs remains readable. See [Sync a project folder](docs/app.md#sync-a-project-folder) to open a desktop project on your phone.

ChronoVault also includes planned **AI Version Review**, which explains what changed between versions, highlights possible issues, and helps users decide which version to keep. Exact changes always come from deterministic diffs, while AI provides the natural-language explanation.

## Planned architecture

- **Flutter** provides one application shell for Linux, Windows, macOS, iOS, and Android.
- **C++20 core** implements the high-performance file engine, custom stacks, version tree, hashing, snapshots, and sync queue.
- **Dart FFI** connects Flutter to the C++ core.
- **Supabase** provides authentication, PostgreSQL metadata, object storage, and realtime notifications.
- The first release uses Supabase directly from the client. A small Edge Function layer can be added later for privileged operations, large-file orchestration, and conflict resolution.
- **AI Version Review** is an opt-in analysis layer over stored diffs. It can summarize changes, identify risks, and compare versions without becoming the source of truth for file contents.

## Repository status

The first parallel batch is implemented. That covers the C++ core foundation, operation engine, version graph, snapshots and offline sync, plus the Flutter shell and the Supabase schema. To set up, build and run everything, see [docs/getting-started.md](docs/getting-started.md). See [tasks.md](tasks.md) for status and verification commands, and [ARCHITECTURE.md](ARCHITECTURE.md) and [AI_CONTEXT.md](AI_CONTEXT.md) before implementing features.

- `core/`: C++20 core (`cmake -S . -B build && cmake --build build && ctest --test-dir build`)
- `contracts/`: frozen JSON and ABI contracts
- `app/`: Flutter application (`flutter test`)
- `supabase/`: migrations, RLS and SQL tests
- `docs/`: module documentation

See [native builds and release artifacts](docs/releases.md) for local packaging commands, Actions downloads and signing requirements.

## License

TBD
