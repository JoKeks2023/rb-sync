<div align="center">

# RB Sync

**Prepare on one Mac. Play on the other.**

A native macOS app for moving your rekordbox library and music folders together through a NAS.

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
> Use one Mac at a time. Close rekordbox on both Macs before syncing and wait for writes to finish. Try disposable copies first and keep a separate backup. Test playback before a gig.

## Set up both Macs

| | Studio Mac | Gig Mac |
|---|---|---|
| **Shared repository** | Choose an empty folder on your mounted NAS. Click **Initialize**. | Choose the same share. Skip initialization. |
| **Local library** | Select the complete rekordbox folder. | Select an empty destination for your first test. |
| **Media folders** | Add each music folder before your first publish. | Add empty local folders with the same names. |
| **First transfer** | Click **Publish** and wait for the snapshot ID. | Click **Pull** and check your tracks. |

**Keep absolute track paths identical.** A folder such as `/Volumes/DJ/Tracks` should have the same location on both Macs. RB Sync matches folders by unique name and preserves their contents. It does not rewrite paths inside proprietary databases. Different home directories or volume names may require relocation in rekordbox.

Choose separate, non-overlapping folders. The media folder names are fixed at first publication. Changing the set requires a fresh repository and local state. The desktop app uses one state directory per user.

## Switching Macs

1. **Before opening rekordbox**, mount the share and choose **Sync Now** from the waveform menu. Wait for success.
2. **After closing rekordbox**, click **Publish**. A change to media alone also creates a new snapshot.
3. **If both Macs changed**, stop and preserve both copies. Review **History** and explicitly restore a version. Restore replaces every selected folder and keeps the previous ones beside them as `RB-Backup-*`. Publish again to make the restored version current.

## What travels with a snapshot?

| Included | Outside the snapshot |
|---|---|
| Entire local rekordbox folder, including databases, artwork and analysis files | Music outside the selected folders |
| All files and subfolders in each selected media folder | Audio drivers, hardware, licenses and settings stored elsewhere |
| SHA-256 manifest, sizes, permissions and parent ID | RB Sync preferences and device state |

Each revision is a full copy. Budget space for staging, backups and history. No automatic cleanup runs. Treat the NAS as private storage. Files and manifests are unencrypted.

## Compatibility and limits

The deployment target is macOS 12. The current build has been exercised on Apple Silicon with synthetic local data. Intel, macOS 12 and 13, real SMB mounts and real rekordbox playback still need validation. Replacing several folders is a sequence of individual swaps. After a crash, inspect every folder before opening rekordbox.

RB Sync is an independent community project, unaffiliated with AlphaTheta or Pioneer DJ. Released under the [MIT License](LICENSE).
