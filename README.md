# ChronoVault

ChronoVault is a fast, cross-platform, Git-like file recovery and version-control application for Windows, macOS, iPhone, and Android.

It records file operations, supports undo and redo, preserves branching version histories, and synchronizes encrypted metadata and file snapshots through Supabase.

## Planned architecture

- **Flutter** provides one application shell for Windows, macOS, iOS, and Android.
- **C++20 core** implements the high-performance file engine, custom stacks, version tree, hashing, snapshots, and sync queue.
- **Dart FFI** connects Flutter to the C++ core.
- **Supabase** provides authentication, PostgreSQL metadata, object storage, and realtime notifications.
- The first release uses Supabase directly from the client. A small Edge Function layer can be added later for privileged operations, large-file orchestration, and conflict resolution.

## Repository status

This repository contains the initial architecture and development plan. See [tasks.md](tasks.md), [ARCHITECTURE.md](ARCHITECTURE.md), and [AI_CONTEXT.md](AI_CONTEXT.md) before implementing features.

## License

TBD
