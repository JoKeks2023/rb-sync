<div align="center">

# RB Sync

**Prepare on one Mac. Play on the other.**

A native macOS app for moving rekordbox, Traktor Pro 3 / 4 and shared music folders together through a NAS.

![macOS 12+](https://img.shields.io/badge/macOS-12%2B-24292f?logo=apple)
![SwiftUI](https://img.shields.io/badge/SwiftUI-native-5064de?logo=swift&logoColor=white)
![Experimental](https://img.shields.io/badge/status-experimental-d97706)
[![MIT](https://img.shields.io/badge/license-MIT-168579)](LICENSE)

[Build the app](INSTALLATION.md) · [CLI guide](USAGE.md) · [How it works](ARCHITECTURE.md) · [Contribute](CONTRIBUTING.md)

</div>

---

Keep a working copy on each Mac. When you finish preparing a set, publish the entire library and selected media folders as one version. The other Mac can pick it up even when the first is powered off.

```mermaid
flowchart LR
    A["Studio Mac"] <-->|Publish / Pull| N[("NAS · version history")]
    N <-->|Publish / Pull| B["Gig Mac"]
```

> [!IMPORTANT]
> Use one Mac at a time. Close rekordbox and Traktor on both Macs before syncing and wait for writes to finish. Try disposable copies first and keep a separate backup. Test playback before a gig.

## Set up both Macs

| | Studio Mac | Gig Mac |
|---|---|---|
| **Shared repository** | Choose an empty folder on your mounted NAS. Click **Initialize**. | Choose the same share. Skip initialization. |
| **Local library** | Select the complete rekordbox folder. | Select an empty destination for your first test. |
| **Media folders** | Add each music folder before your first publish. | Add empty local folders with the same names. |
| **First transfer** | Click **Publish** and wait for the snapshot ID. | Click **Pull** and check your tracks. |

**Keep absolute track paths identical.** A folder such as `/Volumes/DJ/Tracks` should have the same location on both Macs. RB Sync matches folders by unique name and preserves their contents. It does not rewrite paths inside proprietary databases. Different home directories or volume names may require relocation in rekordbox.

Choose separate, non-overlapping folders. The media folder names are fixed at first publication. Changing the set requires a fresh repository and local state. The desktop app uses one state directory per user.

## Add Traktor Pro 3 or 4

Choose the active [Native Instruments Root Directory](https://support.native-instruments.com/support/solutions/articles/69000879521-traktor-error-message-could-not-initialize-traktor-with-root-directory-set-to-) containing `collection.nml` in the matching Traktor row. Leave unused versions blank. Each version gets a separate folder. RB Sync copies the entire directory, including settings and backups. Match software versions and check audio and controller settings on both Macs.

**Add your music once** under Shared media folders. Both DJ apps should reference that same location. Each snapshot stores one copy of each selected folder. Collections, playlists and cues stay in their original formats. There is no cross-app conversion.

Already using RB Sync? Update both Macs first. On the up-to-date Mac, add the profiles and click **Publish**. On the other Mac choose empty destination folders for the new profiles and click **Pull**. Preserve existing collections separately before switching. Removing a published profile or restoring a snapshot with different profiles is blocked.

## Dock launchers

Keep **RB Sync.app** and its three launchers together in one folder. Open RB Sync and click **Dock Apps…** to reveal them in Finder. Drag the launchers you use to the app side of the Dock.

| Badge | Opens after a successful pull |
| --- | --- |
| Blue **RB** | rekordbox |
| Purple **T3** | Traktor Pro 3 |
| Orange **T4** | Traktor Pro 4 |

Choose the original DJ application the first time you use each launcher. If it is already running, clicking its configured launcher brings it forward. The original Dock icons still bypass sync. Remove those shortcuts if you want to avoid accidental direct starts. The actual DJ app may show a separate Dock icon while running.

## Automatic sync

After the first manual sync, enable **Auto-publish** on each Mac and leave RB Sync running in the menu bar. Mount the share before starting a session.

- **Start** with a Dock launcher or **Pull & Open** in the window or waveform menu. Choose the corresponding application once. Option-click to change it. A failed pull blocks launch. Direct launches from Finder or the Dock bypass the preflight.
- **Quit** the DJ application. RB Sync waits at least 15 seconds and checks that both DJ apps are closed locally. If anything changed, it publishes a complete new snapshot. Wait for publication to finish before switching Macs.
- **Overnight**, RB Sync attempts one check between 03:00 and 06:00 local time while awake and idle. It does not wake the Mac. Errors appear in the app. Retry manually if the NAS was unavailable.
- **After changing folders or restoring**, review the setup and re-enable automation.

The NAS stores a linear history. A publish never changes another Mac's active files. RB Sync cannot tell whether the other Mac is editing. If both Macs edit the same base, the first successful publication advances HEAD. The second Mac keeps its local edits and stops for manual recovery. It does not create a remote branch or merge databases.

## Switching Macs manually

1. **Before opening either DJ app**, mount the share and choose **Sync Now** from the waveform menu. Wait for success.
2. **After closing both apps**, click **Publish**. A change to media alone also creates a new snapshot.
3. **If both Macs changed**, stop and preserve both copies. Review **History** and explicitly restore a version. Restore replaces every selected folder and keeps the previous ones beside them as `RB-Backup-*`. Publish again to make the restored version current.

## What travels with a snapshot?

| Included | Outside the snapshot |
|---|---|
| Entire local rekordbox folder, including databases, artwork and analysis files | Music outside the selected folders |
| Selected Traktor root directories | Traktor data outside the selected roots and media folders |
| All files and subfolders in each selected media folder | Audio drivers, hardware, licenses and settings stored elsewhere |
| SHA-256 manifest, sizes, permissions and parent ID | RB Sync preferences and device state |

Each revision is a full copy. Budget space for staging, backups and history. No automatic cleanup runs. Treat the NAS as private storage. Files and manifests are unencrypted.

## Compatibility and limits

The deployment target is macOS 12. The current build has been exercised on Apple Silicon with synthetic local data. Intel, macOS 12 and 13, real SMB mounts and real rekordbox playback still need validation. Replacing several folders is a sequence of individual swaps. After a crash, inspect every folder before opening rekordbox.

RB Sync is an independent community project, unaffiliated with AlphaTheta or Pioneer DJ. Released under the [MIT License](LICENSE).
