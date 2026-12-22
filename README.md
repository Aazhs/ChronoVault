# ChronoVault

ChronoVault keeps a history of files in a folder you choose. Save a file in your usual editor, see what changed, and bring back an earlier version. You can work offline or sign in to open the same project on another device.

[Download the latest release](https://github.com/Aazhs/ChronoVault/releases/latest) · [User guide](docs/user-guide.md) · [Build from source](docs/getting-started.md)

## Download

| Device | Download | First step |
|---|---|---|
| Android | [ARM64 APK](https://github.com/Aazhs/ChronoVault/releases/latest/download/chronovault-android-arm64-v8a.apk) | Open the APK on most modern phones and confirm installation. |
| macOS | [Universal ZIP](https://github.com/Aazhs/ChronoVault/releases/latest/download/chronovault-macos-universal.zip) | Unzip and move the app to Applications. |
| Windows | [x64 ZIP](https://github.com/Aazhs/ChronoVault/releases/latest/download/chronovault-windows-x64.zip) | Extract the whole ZIP and run `chronovault.exe`. |
| Linux | [x64 archive](https://github.com/Aazhs/ChronoVault/releases/latest/download/chronovault-linux-x64.tar.gz) | Extract and run `chronovault/chronovault`. |

See [installation and updates](docs/releases.md) for other Android builds, checksums and signing details. GitHub has no installable iPhone or iPad build.

## Try it in a minute

1. Select **Get started** to use the app folder. No account is required.
2. In **Files**, choose **New file**, name it `notes.txt`, type a line and **Save**.
3. Change the line and save again. Open the file’s **⋮ → Time travel** menu to preview both versions. Choose **Restore this version** to bring one back.

## Open a laptop folder on your phone

1. Start in the app folder on both devices. Choose **Sync → Sign in** and use the same account.
2. On the laptop, go to **Files → New workspace from folder**. Pick a folder such as `minak`, confirm its name and choose **Create workspace**. On a narrow screen, look under **⋮**.
3. Let the first sync finish. On the phone, go to **Sync → Your workspaces**, tap **Open** beside `minak`, then open **Files**.

A workspace is one folder and its history. ChronoVault tracks the open workspace on each device. Keep the app running to record saves from other editors. See the [user guide](docs/user-guide.md) for existing folders, skipped files and sync troubleshooting.

## What you can do

- **Files** — Browse and search folders, edit text, move or rename files, take snapshots and undo or redo changes. Yellow marks pending uploads and red marks failures.
- **History** — Compare versions line by line, start a branch from an earlier version or request an optional AI explanation.
- **Recovery** — Bring back deleted files, restore a whole workspace or check history integrity.
- **Sync** — Queue offline edits, sync encrypted files and paths, review conflicts, see transfer sizes and invite other people.
- **Settings** — Control recording and sync, choose a theme, view diagnostics and check for updates.

Sync leaves working files readable on your device. The server can see metadata such as workspace names and file sizes. Cloud AI review separately sends selected changes and context after you approve the preview. [Read about privacy and recovery](docs/user-guide.md#privacy-and-sharing).

## Developer documentation

- [Setup and tests](docs/getting-started.md) · [Command-line tool](docs/cli.md) · [Packaging and releases](docs/releases.md)
- [Flutter app and native interface](docs/app.md) · [C++ workspace](docs/core/workspace.md) · [External file capture](docs/core/capture.md)
- [Version history](docs/core/graph.md) · [Snapshots](docs/core/snapshot.md) · [Offline queue](docs/core/sync.md)
- [Cloud sync and AI review](docs/cloud.md) · [Supabase schema and permissions](docs/supabase.md)
