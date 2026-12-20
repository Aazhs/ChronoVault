# ChronoVault

ChronoVault is a fast, cross-platform, Git-like file recovery and version-control application for Windows, macOS, iPhone, and Android.

It records file operations, supports undo and redo, preserves branching version histories, and synchronizes encrypted metadata and file snapshots through Supabase.

ChronoVault also includes planned **AI Version Review**, which explains what changed between versions, highlights possible issues, and helps users decide which version to keep. Exact changes always come from deterministic diffs, while AI provides the natural-language explanation.

## Planned architecture

- **Flutter** provides one application shell for Windows, macOS, iOS, and Android.
- **C++20 core** implements the high-performance file engine, custom stacks, version tree, hashing, snapshots, and sync queue.
- **Dart FFI** connects Flutter to the C++ core.
- **Supabase** provides authentication, PostgreSQL metadata, object storage, and realtime notifications.
- The first release uses Supabase directly from the client. A small Edge Function layer can be added later for privileged operations, large-file orchestration, and conflict resolution.
- **AI Version Review** is an opt-in analysis layer over stored diffs. It can summarize changes, identify risks, and compare versions without becoming the source of truth for file contents.

## Repository status

This repository contains the initial architecture and development plan. See [tasks.md](tasks.md), [ARCHITECTURE.md](ARCHITECTURE.md), and [AI_CONTEXT.md](AI_CONTEXT.md) before implementing features.

## License

TBD
