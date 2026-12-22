# ChronoVault user guide

[Download ChronoVault](https://github.com/Aazhs/ChronoVault/releases/latest) and follow the [installation steps for your device](releases.md). Most Android phones use the ARM64 APK.

## Start with one folder

Choose **Get started** to use the app folder. To work locally in an existing folder, select **Choose another folder** where available. You can start without an account.

A **workspace** is a folder and its history. ChronoVault tracks one open workspace per device. Check the name at the top of **Files** before editing. Use **Files → ⋮ → Change workspace** to switch local folders.

## Open a laptop project on your phone

Choose **Get started** on both devices for a fresh setup. Signing in can connect the open folder to your default workspace. Check that folder for private files first.

1. On both devices, choose **Sync → Sign in**. If you’re new, choose **New here? Create an account** once. Confirm your email if prompted, then sign in with the same account on both devices.
2. If you only need the default app folder, wait for **My workspace** to sync and skip to step 5. To add a separate project, choose **Files → New workspace from folder** on your laptop. On narrow screens, open **⋮** to find it.
3. Pick the project folder, for example `minak`. Check the name and choose **Create workspace**. If you already have an unlinked folder open, use **Files → ⋮ → Sync this folder**. If the project is already listed under **Your workspaces**, open that copy.
4. Keep the laptop app open while the first upload finishes. Check **Sync** for errors and **Settings → Record external saves** for skipped files. If automatic sync is off, choose **Sync now**.
5. On the phone, go to **Sync → Your workspaces**. Tap **Open** beside `minak`, then go to **Files**. If it says **open here**, go straight to **Files**. Each project gets its own folder on the phone.

**Test both directions.** Save a line in a new file called `notes.txt` on the laptop. After sync finishes, open it on the phone, add a second line and save. Check the laptop for the new line. Finish syncing on one device before editing the same file on the other.

## Find and change files

- Expand folders in **Files** or search by name or path. A yellow upload icon means a change is waiting to sync. Red means a sync attempt failed. A folder can show the status of files inside it.
- Choose **New file** to create a file. Open a text file to edit it, then choose **Save**. Its **⋮** menu offers **Rename**, **Move**, **Delete** and **Time travel**.
- Keep ChronoVault open while using another editor. On desktop it can be minimized. After a save, check **History** or the layers icon in **Files** to see the recorded change in the undo stack.
- Use **Files → ⋮ → Take snapshot** to capture the current folder contents. Use **History → ⋮ → New branch from here** on a version to try a different direction.

## Undo or recover a change

| What happened? | What to do |
|---|---|
| I just made a mistake. | Choose **Undo** in **Files**. Use **Redo** to reapply it. The layers icon shows both stacks. |
| I want an older copy of one file. | Beside the file, choose **⋮ → Time travel**. Move through the versions, preview the text and choose **Restore this version**. |
| I deleted a file. | Open **Recovery**, find the file and choose **Bring back**. |
| I want to see what changed. | In **History**, open a version’s **⋮ → Compare with current**. Use **Select to compare** to pick versions yourself. |
| I need to roll back the whole folder. | Save any pending edits. Compare the version first, then use **History → ⋮ → Restore workspace to this**. This can change several files and sync those changes to other devices. |
| I want to check the saved history. | In **Recovery**, choose **Verify** under **Check history integrity**. |

On desktop, use **Ctrl+S** to save, **Ctrl+Z** to undo and **Ctrl+Shift+Z** to redo. On Mac, use **Cmd** in place of **Ctrl**. In Time travel, use the left and right arrows.

## If a change is missing

| Symptom | What to check |
|---|---|
| The project is missing on the phone. | Check the account on both devices. In **Sync → Your workspaces**, tap the refresh icon. Open the project with the matching name. |
| An edit is missing from History on the laptop. | Save the file to disk inside the open folder. Check **Settings → Workspace → Record external saves** and choose **Resume capture** if paused. Check the skipped and error counts. |
| The edit is in History but missing on the phone. | Bring both apps to the foreground. Choose **Sync now** on the laptop, then on the phone. If you see **Retry now**, check the connection and retry. |
| Both devices changed the same file. | Choose **Review** in **Sync**. Compare the conflicting branch with your current version before restoring anything. |
| The app asks for a password again. | Confirm your account password to open the project. Older or invited workspaces may need a recovery key. |

External recording starts enabled. It skips Git metadata, common build and dependency folders, temporary files and symbolic links. External saves over 32 MiB on desktop or 8 MiB on mobile are skipped. Custom `.gitignore` rules do not control sync. Check the folder for private files before linking it.

Recording stops when you quit. Phones can suspend the app in the background. Reopen it and use **Sync now** to catch up. Keep a separate backup of important data, especially files that were skipped or deleted while recording was off.

## Privacy and sharing

- **Sync** encrypts file contents and paths before upload. Workspace names, sizes, membership and timing remain visible to the service. Working files stay readable on disk.
- **Your own devices** normally use your account to unlock projects. For an older workspace, use **Sync → Advanced settings → Show recovery key** on an unlocked device. Store the key privately. On the locked device, select **Import recovery key** or **Trouble unlocking?**, enter the key and select **Save and unlock**.
- **Sharing** is optional. Owners can use **Sync → Advanced settings → Members → Invite** to add an existing account. Viewers can download changes and editors can also upload. An invited member needs the workspace key separately. Share it only with someone you trust through a private channel.
- **AI review** is off by default. Turn on **Settings → Allow AI version review**, compare versions and choose **AI review**. Check the privacy preview before choosing **Run review**. Signed-in cloud review sends selected changes and surrounding text for analysis. Signed-out review uses local rules. A review never edits your files.

## Manage sync and updates

- Turn off **Sync automatically** to control when you send and receive changes. **Stop syncing** unlinks the current folder and keeps local history and the cloud copy. Use **Settings → Record external saves** to control recording in other editors.
- Open **Sync → Advanced settings → Last sync** to see transfer sizes. In **Settings**, you can also change the theme, view diagnostics and check for updates.
- When **Update available** appears, choose **Open release**, download the package for your device and confirm installation. Back up first. If Android rejects an older installation’s update, [check the signing notes](releases.md) before uninstalling.
