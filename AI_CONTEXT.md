# AI Context for ChronoVault

You are contributing to ChronoVault, a cross-platform Git-like file recovery application.

## Non-negotiable goals

- Use C++20 for core data structures and file-domain logic.
- Use Flutter for Windows, macOS, iOS, and Android application delivery.
- Use Supabase for authentication, metadata, object storage, and realtime signals.
- Keep the app usable offline and synchronize safely later.
- Preserve history. Never silently destroy a branch or overwrite a newer version.
- Keep UI responsive. Long file and network work must be cancellable and off the UI thread.
- Make AI Version Review opt-in, explainable, and advisory. Exact diffs remain authoritative.

## Data-structure requirements

The implementation must visibly and testably use a custom undo stack and redo stack. A version tree stores branches. A queue stores pending sync operations. Hash-indexed metadata provides fast lookup. Do not replace these with framework history helpers.

## Engineering rules

- Prefer small interfaces and dependency injection.
- Keep filesystem, cloud, and UI adapters separate from domain logic.
- Never trust paths, remote metadata, or downloaded content without validation.
- Add tests with every feature and document public APIs.
- Preserve the C ABI once Flutter integration begins. Extend it compatibly.
- Use fakes and fixtures so each developer can work independently.
- Never let an AI response rewrite a file, approve a destructive action, or replace a deterministic diff.
- Minimize AI context, protect sensitive content, record provider/model metadata, and handle unavailable or incorrect AI responses gracefully.
- Ask before changing the architecture, storage model, or public interface.

## Definition of done

A feature is complete when it has implementation, unit or integration tests, error handling, documentation, and a reproducible command or workflow for verification.
