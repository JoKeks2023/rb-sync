# Install or build RB Sync for macOS

## Mac installer

Download the ZIP from [GitHub Releases](https://github.com/JoKeks2023/rb-sync/releases). It is notarized by Apple, built for Intel and Apple Silicon and contains a single **RB Sync Installer.app**. Quit RB Sync from its menu bar before updating. Unzip the package, open the installer and review the Dock selection. **Installieren** copies all four applications into `~/Applications/RB Sync`. No administrator rights are needed. rclone, rekordbox and Traktor remain separate installations.

| Dock item | Action |
| --- | --- |
| RB Sync | Open settings, sync, verify or restore |
| RB Sync – RB | Pull and open rekordbox |
| RB Sync – T3 | Pull and open Traktor Pro 3 |
| RB Sync – T4 | Pull and open Traktor Pro 4 |

By default the main app and RB launcher are selected. Clear every checkbox to leave the Dock alone. Selected entries are added or repointed to the installed apps. Existing unselected entries stay as they are. The Dock may restart briefly. If macOS prevents changes, choose **Im Finder zeigen** and drag the launchers to the Dock manually. Keep the four apps together. The original DJ app icons still bypass RB Sync.

When updating a recognized installation, the previous app folder goes to Trash after replacement. Extra files block replacement. The installer does not copy, delete or synchronize music or modify library settings. Existing RB Sync preferences still apply when opening the installed app.

### Homebrew

```sh
brew tap JoKeks2023/rb-sync
brew trust --cask jokeks2023/rb-sync/rb-sync
brew install --cask rb-sync
```

Homebrew asks for the trust step because this is not an official tap. It puts the four apps into `/Applications/RB Sync` without opening the installer. Use either Homebrew or the installer on a Mac. When switching, move the other `RB Sync` folder to the Trash. Settings are kept. Quit RB Sync, rekordbox and Traktor before `brew upgrade`.

Development-signed builds are local test artifacts. Do not distribute them as notarized releases.

## Xcode

1. Open **RBSync.xcodeproj**. Choose the shared **RBSync** scheme and **My Mac**.
2. Choose **Product → Build** (⌘B) to build the desktop app, three Dock launchers, the CLI and the installer. Use **Product → Test** (⌘U) to run the synthetic sync tests.
3. In the Products group, reveal **RB Sync Installer.app** in Finder and use the installer above. For manual installation, reveal **RB Sync.app** instead. Copy it and the RB, T3 and T4 apps to the same folder under Applications. Keep the four names unchanged.
4. Quit older copies and open the new **RB Sync.app**. Click **Dock Apps…** and drag the launchers to the Dock. Replace old Dock references if necessary.

The deployment target is macOS 12. The default signature is local and ad hoc. For distribution, configure your signing identity and team locally and use **Product → Archive**. Builds are not notarized by default.

Running the shared scheme from Xcode sets `RB_SYNC_PROFILE=Development`. That profile has its own preferences and state folder and starts without a library, so development never opens the installed setup. Installed apps do not set it.

Six tests create real disk images. They are skipped unless `RB_DISK_IMAGE_TESTS=1` is set in the test environment.

## Targets

| Target | Product |
| --- | --- |
| Installer | RB Sync Installer.app with the four embedded applications |
| RBSync | RB Sync.app, including the menu bar controls |
| RBSyncCore | Statically linked framework shared by the products |
| RBSyncCLI | rb-sync |
| RekordboxLauncher | RB Sync – RB.app |
| Traktor3Launcher | RB Sync – T3.app |
| Traktor4Launcher | RB Sync – T4.app |
| RBSyncTests | XCTest bundle |

The main bundle ID is `com.jokeks2023.rbsync`. On first launch the app imports known local preferences from the previous bundle ID. Review the folders and automatic publishing setting before using the new build.

## CLI and storage

Copy the built `rb-sync` executable to a directory on your PATH. The separate Swift package remains available for CLI-only development.

Mount a private share in Finder. Create a dedicated empty directory for the first setup. Use local APFS destinations with existing parent folders. Budget space for staging, full snapshots and backups. Test on disposable copies before using production data.
