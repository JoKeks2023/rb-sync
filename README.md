<div align="center">

<img src="Resources/AppIcon.svg" width="112" height="112" alt="RB Sync">

# RB Sync

**Prepare a set on one Mac. Pick it up on the other.**

Sync rekordbox, Traktor Pro 3 / 4 and shared music folders through an external SSD, your NAS, rclone, Google Drive or OneDrive.

`macOS 12+` &nbsp; `SwiftUI + CLI` &nbsp; `Pre-release` &nbsp; `MIT`

**[Download for macOS](https://github.com/JoKeks2023/rb-sync/releases)** · [Homebrew](INSTALLATION.md#homebrew) · [Website](https://jokeks2023.github.io/rb-sync/)

[Install or build](INSTALLATION.md) · [External SSD](#external-ssd) · [First sync](#first-sync) · [rclone](#rclone--beta) · [Dock launchers](#dock-launchers) · [v1 checklist](V1.md)

</div>

---

Each Mac keeps a local library. When you finish a session, **Publish** saves the entire setup as one version on a mounted share. **Pull** retrieves that version on the next Mac, even if the first Mac is off.

```text
 Studio Mac                NAS                  Gig Mac
 ┌──────────┐         ┌──────────────┐         ┌──────────┐
 │ Library  │ Publish │ Snapshot 003 │  Pull   │ Library  │
 │ + tracks │ ──────► │ Snapshot 002 │ ──────► │ + tracks │
 └──────────┘         │ Snapshot 001 │         └──────────┘
                      └──────────────┘
```

> [!WARNING]
> **Edit on one Mac at a time.** RB Sync can check which apps are running locally. It cannot see a session on the other Mac. This is a pre-release build. Start with disposable copies, keep an independent backup and test playback before a gig.

## Transfer changes, keep the full history

Publish once to seed the NAS. Each subsequent snapshot lists the complete setup and points to earlier copies of unchanged files. Changing a playlist uploads the changed database file and the manifest. The other Mac reuses matching local tracks. Files are compared by SHA-256, including when a track was renamed.

**Update both Macs before publishing with this version.** Existing full snapshots remain readable. Older clients cannot reconstruct incremental snapshots. Keep the whole repository together. Deleting a snapshot folder manually can break newer versions.

### Check both Macs

1. Close the DJ apps, publish on the first Mac and pull on the second.
2. Run **Verify** on each Mac. It reads the complete current setup locally and from the NAS. Use it before a gig or whenever storage integrity is in doubt.
3. Open **Status**. Look for the same HEAD and **local + NAS verified** (or **local + SSD verified**) for both device IDs. Check the timestamps. A routine sync reports **local matched HEAD** when it has checked just the local tree against the manifest.

These are last-known checks. An offline Mac can change after its last report. A failed verification leaves your libraries in place. Preserve both copies and investigate differences before restoring.

## External SSD

Keep an independent backup and quit rekordbox and Traktor on both Macs. Use a writable external volume with a stable UUID. APFS is recommended. RB Sync never formats the disk.

1. **Gig Mac** · Choose **Folder / SMB → External SSD…** and create an empty subfolder on the disk. Confirm creation once. Check the rekordbox library, Traktor profile folders and shared media folders. Keep these separate from the SSD repository.
2. **Publish** and wait for confirmation. The first transfer copies directly into an unpublished SSD snapshot and verifies it before advancing HEAD. Click the eject icon and wait for the safe-to-unplug message.
3. **Studio Mac** · Choose **External SSD…** and select the same repository folder. Configure matching profiles and media folder names. Keep absolute track paths identical because RB Sync does not rewrite database references.
4. **Pull** into empty destinations. If you already have different local data, **Import latest…** replaces all selected folders after confirmation and retains the old folders as adjacent `RB-Backup-*` copies. This is a replacement, not a database merge. Check every destination and allow space for the incoming copy. Run **Verify** and check a playlist, cues and audio playback.
5. After prep, close both apps and **Publish** on the Studio Mac before ejecting. **Pull** on the Gig Mac. Optionally enable **Sync on connect** on each Mac after the first successful manual sync. It can publish or pull and waits for DJ apps to close. Conflicts require manual review.

**After a disconnect during copying** (0.2.2 and later), reconnect the original SSD to the same Mac, open RB Sync and close both DJ apps. Publish, Pull and confirmed imports resume automatically even with **Sync on connect** off. RB Sync rechecks the local files and repository version, compares existing 1 MiB blocks and rewrites missing or damaged blocks. Verification can still take time. If the interruption happened during the final commit, use **Status** and follow the recovery instructions.

Use **Resume** to retry manually. If the folders or version changed, review both copies first. **Forget…** clears the local request and leaves partial files on disk. Keep backups until you have verified the result.

RB Sync matches the disk by volume UUID, relative path and repository ID. **Previous storage** returns to the previous target. SSD and NAS have independent histories and sync state, while both use the same local DJ folders. Changes imported from one target will appear as local edits to the other. The SSD mode has automated tests using simulated disks. Physical ejection and reconnect still need hardware testing.

### Transfer controls

- **Pause** holds the running SSD job at a safe checkpoint. Keep the disk attached and choose **Continue** to proceed. **Stop** ends the job at a checkpoint and retains staged data for manual **Resume**. If you stop before staging begins, start the action again. Final publication, recovery and folder swaps cannot be cancelled.
- RB Sync requests protection against idle system sleep while syncing. Closing the lid, forced sleep, device removal and power loss can still interrupt a transfer. After 90 seconds without progress the app warns you. A blocked system call may take time to return.
- **Status** reports other SSD partial uploads and known local staging folders from forgotten downloads. Another Mac may still need them. There is no automatic deletion.
- Under the storage menu, **Local diagnostics…** shows up to 64 events with UTC timestamps, operation and phase categories and error codes. **Clear log** removes them. No raw error messages, paths, filenames or device identifiers are logged.
- Before the first checksum, RB Sync looks for everything that would stop the transfer: unreadable files, symbolic links and, when publishing to exFAT, names the disk cannot store. It lists all of them at once under **Show All…**. RB Sync never renames your files, because rekordbox and Traktor would lose them.
- macOS stores nearly every file name on exFAT, including characters Windows forbids and invisible ones. RB Sync tests unusual names with empty files in a temporary folder on the disk and removes that folder again. While copying, it rechecks the drive identity and remaining space. Keep an independent backup and use a disposable setup for first tests.

### If space runs out

For a first publish, check free space on the Mac and the destination before starting. On exFAT, many small analysis files may consume more space than their combined logical sizes. From 0.2.3 the estimate accounts for the destination allocation unit. **External SSD** skips a full local staging copy. Selecting the same disk as a regular folder can require an additional local copy.

A preflight failure reports required and available space. If a write fails later, note the operation and error code. ENOSPC means the filesystem reported insufficient space. EDQUOT indicates a quota limit. A free-space reading after cleanup can be higher than at the instant of failure. Keep the SSD folder and backups intact. Follow **Status** for recovery or use **Resume** after addressing the issue. Transfers started before 0.2.2 cannot resume.

## rclone · Beta

Choose **Folder / SMB → rclone…** in RB Sync. The setup assistant can create a private connection or use an [existing rclone remote](https://rclone.org/docs/). No mount or FUSE is required.

1. Install rclone on both Macs with Homebrew or put the executable in `/usr/local/bin`. For a first test, select **Local test folder** and choose a disposable folder outside the libraries.
2. Select **Create** on the first Mac. For OneDrive, Google Drive, Dropbox or Box, choose **Sign In & Connect** and finish in the browser. The wizard uses rclone’s provider defaults. If a custom OAuth client, a specific drive or another backend is required, choose **Existing remote** after configuring [rclone](https://rclone.org/commands/rclone_config/).
3. Save the private **Pairing Code**. The repository lives under `RB-Sync/<code>/`. Select only synthetic libraries, close the DJ apps and click **Publish**. Wait for confirmation.
4. On the other Mac choose the same storage, select **Join**, enter the code, select empty local destinations and **Pull**. Run **Verify** on each Mac.
5. Publish manually from one Mac at a time. **Sync Now** can publish too. Automatic publication is disabled for rclone.

The wizard creates a private rclone configuration in the user's Application Support directory. Login tokens are stored in that file with user-only permissions, outside Keychain. **Disconnect** removes the managed configuration and returns to the previous folder. It preserves remote data and independently configured remotes. Revoke provider access separately. For existing remotes use the default non-interactive configuration. Shell environment overrides and interactive configuration passwords are unsupported. RB Sync does not encrypt remote objects itself.

**Conflict handling.** Backends differ in their consistency guarantees. Concurrent publications can produce two successors. As soon as both are visible, RB Sync stops and retains both. Keep both local libraries and the remote intact for manual recovery. Never delete a version to force a sync.

Tested with the local rclone backend and synthetic data. Live cloud providers, performance and provider-specific failure modes need testing before use with a real set.

## Google Drive and OneDrive · Beta

**Use disposable libraries and test accounts.** The HTTP adapters have automated tests with simulated responses. Live authorization, account policies and concurrent writes against the real services still need validation. Cloud files and manifests have no end-to-end encryption. Keep an independent backup.

Choose **Folder / SMB → Google Drive** or **OneDrive** in the Mac app. The provider menu selects a single active destination. Switching targets disables automatic publication. A new cloud repository starts its own history. It does not import historical NAS versions.

| Provider | Register once for both Macs | Access |
| --- | --- | --- |
| Google Drive | Enable Drive API in a Google Cloud project, configure the OAuth consent screen and test users, then create a [Desktop app OAuth client](https://developers.google.com/identity/protocols/oauth2/native-app). Enter its client ID and desktop secret if required. | [Private application data](https://developers.google.com/workspace/drive/api/guides/appdata) via drive.appdata |
| OneDrive | Create a public desktop client in Microsoft Entra with the account types you need, a Mobile and desktop applications redirect of `http://localhost` and delegated Files.ReadWrite.AppFolder permission. Use the application client ID. | [OneDrive app folder](https://learn.microsoft.com/en-us/graph/onedrive-sharepoint-appfolder) and offline_access |

1. On the first Mac, leave the pairing code empty and sign in through your browser. Keep the **Pairing Code** private and save it before disconnecting. Select only your synthetic libraries, close the DJ apps and choose **Publish**.
2. On the second Mac, enter the same OAuth client ID and pairing code. Sign into the same account. Choose matching test folders with empty destinations, check **Status**, then **Pull**.
3. Run **Verify** on each Mac and compare the version IDs. Cloud verification receipts apply to the current operation only. Change one test track and repeat in reverse. Use **History** to test a restore.
4. **Disconnect** removes the local login and returns to the previous folder target. The cloud history and local cache remain. Reconnect with the saved code. Revoke account access separately in provider settings if required.

The browser login uses PKCE and a temporary loopback listener. Refresh tokens and the optional desktop secret go into macOS Keychain. No OAuth registration is bundled. Never commit credentials or pairing codes. Cloud operations require connectivity. The SMB offline launcher is specific to SMB.

## First sync

[Install RB Sync](INSTALLATION.md#mac-installer) on both Macs and mount the same private NAS share. Close rekordbox and Traktor. Start on the Mac that already has the set you want to transfer.

| In RB Sync | First Mac | Second Mac |
| :--- | :--- | :--- |
| **NAS** | Select an empty folder and click **Initialize** once. | Select the same folder. Skip initialization. |
| **rekordbox** | Select the full library. The default is `~/Library/Pioneer/rekordbox`. | Choose an empty local destination. |
| **Traktor Pro 3 / 4** | For each version you use, select its root containing `collection.nml`. | Select a separate empty folder for each matching version. |
| **Media** | Add each music folder once, even if both apps use it. | Create and select empty folders with matching names. |
| **Transfer** | Click **Publish**. Wait for the snapshot ID. | Click **Pull**. Confirm that **Status** shows matching Base and HEAD IDs. |

Use separate folders that do not contain one another. Keep **absolute track paths identical** on both Macs. For example, mount the music volume as `/Volumes/DJ/Tracks` on each machine. RB Sync copies the databases unchanged. It cannot repair references to different usernames or volume names.

Before switching back, check a familiar playlist, play a track, inspect a hot cue and verify the beatgrid. Then close the DJ apps, publish from the second Mac and pull on the first.

## SMB reconnect and offline sets

1. Connect the trusted share in Finder. Save the login in the macOS Keychain when prompted. Select the repository in RB Sync while the share is mounted.
2. Run **Verify** after your first sync on each Mac. Check that the **SMB** row shows **Connected** before leaving home.
3. Keep RB Sync running for **Auto-reconnect**. It checks at startup, after wake, on network and volume changes and before operations. Retries back off to five minutes. Disable automatic mounts when traveling on untrusted networks. **Sign In…** allows the system login prompt if the share is disconnected.

RB Sync stores a credential-free server address, relative folder and repository ID in local preferences. macOS manages authentication. A new mount path is accepted only for the configured share and previously recorded repository ID.

If the share is unreachable, use a Dock launcher or **Pull & Open** and choose **Open Offline**. This checks the local baseline, folder configuration, file presence and recovery state. The remote version remains unknown. Run **Verify** online for a full checksum audit. A new setup, missing cache, missing files or unfinished recovery can block offline launch.

With auto-publish enabled, an offline publication is queued until connectivity returns and the DJ apps are closed. Otherwise publish manually. A remote change can cause a conflict. Confirm the result before switching Macs.

## Quick Sync before launch

**Pull & Open** and the Dock launchers automatically reuse SHA-256 checksums when this Mac is already on the published version. RB Sync lists the local folders, checks file metadata and asks macOS for changes since the last scan. New or flagged files are read again. A new version, missing cache or unreliable event history triggers a full local scan.

An unchanged launch leaves the NAS receipt untouched. The timestamp under **Status** still reflects the last confirmation. Use **Verify** on each Mac for a fresh byte-by-byte checksum audit, especially before a gig. Quick Sync cannot detect silent corruption that leaves file metadata and events unchanged.

## Music paths before launch

DJ libraries store absolute file paths. **Pull & Open** and the Dock launchers check them after a successful sync or offline check and before the DJ app starts. **Paths…** runs the same check at any time. Everything is read-only. RB Sync never edits a database or moves a track.

| App | Source |
| :--- | :--- |
| rekordbox | A collection exported with **File → Export Collection in xml format**. Save it as `rekordbox.xml` at the top of a synced media folder and both Macs find it. Export again after changes. |
| Traktor Pro 3 / 4 | `collection.nml` in the selected root |

rekordbox encrypts its own database, so RB Sync does not read it. Without a current export the result is **not verified**, never a success. The app still opens and the status line says so.

The report separates missing files, a different path on this Mac, disconnected volumes, unreadable files, cloud-only files and references that cannot be checked. A file with the same name elsewhere does not count as a match. If tracks are affected, choose **Show Details**, **Open Anyway** or **Cancel**. Accepting a set of tracks silences the warning until that set changes. The check confirms that files exist. It does not compare their audio or prove that a track plays.

## Dock launchers

Keep the four apps together. Click **Dock Apps…** in RB Sync and drag the launchers you use to the Dock.

| Launcher | Opens after a successful pull |
| :--- | :--- |
| 🟦 **RB** | rekordbox |
| 🟪 **T3** | Traktor Pro 3 |
| 🟧 **T4** | Traktor Pro 4 |

Choose the original DJ application the first time. Option-click **Pull & Open** to change it. If the configured app is already running, the launcher brings it forward. Opening the original app directly bypasses the pull.

### After a session

**Manual** · Close both DJ apps, let writes finish and click **Publish**. Wait for success before switching Macs. Use **Pull** on the next Mac. **Sync Now** can also publish pending local changes when your base is current.

**Automatic** · After your first successful sync, enable **Auto-publish** and keep RB Sync running. It waits at least 15 seconds after quitting a DJ app and checks that both are closed locally. It also checks once between 03:00 and 06:00 local time if the Mac is awake. Changing folders or restoring turns automation off.

The menu bar shows transfer arrows when idle, an hourglass during work and a warning triangle on error. Hover for the latest message. Confirm publication before shutting down.

## What gets copied?

| Included in every snapshot | Outside the snapshot |
| :--- | :--- |
| Entire rekordbox folder, including databases, artwork and analysis | Drivers, licenses and settings stored elsewhere |
| Selected Traktor roots, including collections, settings and backups | Conversion of playlists or cues between DJ apps |
| All selected media, with unchanged files referenced from earlier versions | Music outside those folders |

Each version includes a SHA-256 manifest. Plan space for the first full copy, changed files, manifests, staging and local backups. A restore downloads the complete selected version. History is retained indefinitely. Files and manifests are stored in plaintext on the share.

<details>
<summary><strong>Adding Traktor to an existing setup</strong></summary>

Update both Macs first. On the current Mac, select the new Traktor root and click **Publish**. On the other Mac, choose an empty destination for the new profile and click **Pull**. Match DJ software versions and check local controller and audio settings.

The media folder set is fixed at first publication. Changing it needs a new repository and local state. The desktop app keeps separate state for each paired cloud repository and the folder target. Removing a published Traktor profile or restoring across different profile sets is blocked.

</details>

## When something goes wrong

| Situation | What to do |
| :--- | :--- |
| NAS offline | Use **Sign In…** or [open offline](#smb-reconnect-and-offline-sets) with an existing local setup. Never initialize a replacement over an unavailable share. |
| Both Macs changed | Preserve both local copies. The first successful publish advances HEAD. The other Mac keeps its edits locally. There is no automatic database merge or remote conflict branch. |
| Wrong version | Open **History**, choose **Restore…** and review the selection. This replaces all selected folders. Previous folders remain beside them as `RB-Backup-*`. Publish the restored version to make it current. |
| Interrupted SSD copy | For a copy started in 0.2.2 or later, reconnect the original SSD on the same Mac with RB Sync open and DJ apps closed. See [SSD copy recovery](ARCHITECTURE.md#ssd-copy-recovery). |
| Interrupted commit or other transfer | Keep both DJ apps closed. Reconnect the original volumes and choose **Status**. Recovery can roll back folder swaps. Check the result and retry separately. If recovery stops, keep every backup and the local state. [Recovery guide](ARCHITECTURE.md#recovery) |
| Tracks not found | Open **Paths…**. Connect the named volume or use identical folder paths on both Macs. Otherwise relocate the tracks inside the DJ app. |
| Folder cannot be replaced | Pull needs a local APFS folder inside a normal parent folder. A whole volume or a protected folder such as `~/Music` itself cannot be swapped. Choose a subfolder. |
| Out of space | Check available space on both the Mac and the destination, including applicable quotas. A failed transfer can release space during cleanup. Leave RB-Backup folders and the local state intact. Run **Status** before retrying. |

## Project

[Installation](INSTALLATION.md) · [CLI reference](USAGE.md) · [Snapshot protocol](ARCHITECTURE.md) · [Release checklist](V1.md) · [Contributing](CONTRIBUTING.md) · [Maintainer handoff](handoff.md)

RB Sync is an independent community project, unaffiliated with AlphaTheta, Pioneer DJ or Native Instruments. Released under the [MIT License](LICENSE).
