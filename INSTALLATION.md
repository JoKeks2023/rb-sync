# Build RB Sync for macOS

## Xcode

1. Open **RBSync.xcodeproj**. Choose the shared **RBSync** scheme and **My Mac**.
2. Choose **Product → Build** (⌘B) to build the desktop app, three Dock launchers and the CLI. Use **Product → Test** (⌘U) to run the synthetic sync tests.
3. In the Products group, reveal **RB Sync.app** in Finder. Copy it and the RB, T3 and T4 apps to the same folder under Applications. Keep the four names unchanged.
4. Quit older copies and open the new **RB Sync.app**. Click **Dock Apps…** and drag the launchers to the Dock. Replace old Dock references if necessary.

The deployment target is macOS 12. The default signature is local and ad hoc. For distribution, configure your signing identity and team locally and use **Product → Archive**. Builds are not notarized by default.

## Targets

| Target | Product |
| --- | --- |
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
