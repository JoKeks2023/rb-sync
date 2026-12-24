# RB Sync maintainer handoff

Start here if taking over the local v1 work. Music path validation is implemented. No known code task is left that can be finished without manual acceptance or hardware. The release candidate is packaged. The next step is the remaining manual check, then hardware acceptance. Release notes are drafted in [RELEASE-NOTES.md](RELEASE-NOTES.md). See [CLAUDE.md](CLAUDE.md) for constraints. The product goal is the same usable DJ setup on a gig Mac and a studio Mac, including rekordbox, Traktor Pro 3 and 4 and shared media. Communicate with the owner in German.

## Find the right checkout first

- The app lives on local branch `codex/v1-prep` in the linked worktree `.build/v1-prep` under the outer checkout. The outer checkout is a separate website branch with uncommitted changes. Leave it intact. Run `git worktree list`, then check `git status -sb` and `git log -5 --oneline` inside the app worktree. Do not clean the outer build directory. It contains the app worktree and private packages.
- The source is now **1.0.0 (9)**. It only corrects the storage name in verification messages. The (8) Release package comes from `0081633`, which only adds a linker setting. `d865967` contains the path check and transfer hardening. The previous package is **0.2.4 (6)** at `dca8fd1`. `2ff0f48` is the 0.2.1 installer revision. Use `git show <revision>:<file>` for comparison without switching branches. A fresh clone of JoKeks2023/rb-sync may lack this local work.
- Local v1 preparation only. Do not push, merge, publish a release, replace an installation or distribute a development-signed build by default. Windows is deferred. Keep macOS 12 as the deployment target, with macOS 13.7.7 and 27 as priority systems.
- Before **every** commit, push or merge follow [CONTRIBUTING](CONTRIBUTING.md). Check the diff, staged files, author and committer aliases, allowed commit addresses, binaries and history being shared. Run `git diff --cached --check` and `.githooks/check`. Keep personal paths, disk labels, hostnames, raw logs, credentials, signing identities and libraries out of Git.

## Current incident and safe next step

The other Mac ran **0.2.1**, selected **Sync** with an exFAT SSD, saw a disk-full/quota error and then **Base none · HEAD empty**. Free space was reported on both volumes. The owner supplied approximate aggregate sizes before and after the run. For incident work only, see the optional local note `.build/ssd-context.md` if present. Keep it out of Git. The failed operation and underlying system error are still unknown. No reproduction yet.

- With no local base and no published HEAD, Sync takes the publish path if local data qualifies. HEAD empty describes the selected repository. It does not prove that the SSD is empty or that the source was lost. Confirm the selected repository and whether the user chose External SSD or a regular folder on that disk. Only External SSD skips a full local payload stage.
- 0.2.1 has no Resume button or durable copy record. Its normal error path tries to remove an incomplete unpublished upload. Space seen afterwards may have been reclaimed. 0.2.2 cannot resume that earlier attempt. Keep the original data, repository, backups and state intact. Never empty the disk, manually promote a snapshot, delete a lock or use Restore as a diagnostic.
- The aggregate figures are already known. Avoid requesting them again. Avoid collecting paths or personal screenshots. Check whether a completed version was expected on this disk. If yes, resolve the repository identity before any new publish. Keep DJ apps closed. Status can perform recovery and is not a read-only diagnostic.
- In 0.2.1 and 0.2.2 the preflight error gives required and available bytes. The generic runtime message combines ENOSPC, EDQUOT and Cocoa out-of-space errors. It cannot identify the failing volume. exFAT allocation rounding is a hypothesis. The old estimate adds 4 KiB per entry and a 16 MiB reserve per device. Also evaluate metadata, temporary writes and local staging. Separately test synthesized permissions and metadata copying on exFAT because local verification compares modes.
- The 0.2.3 (5) source adds VolumeLayout, phase-specific WriteContext diagnostics and tests in SyncTests.swift. The allocation unit is measured separately for each destination. A resumed copy credits allocated blocks. Review [space accounting](ARCHITECTURE.md#recovery) and check the test status below before handing out a build.
- Compare estimates with actual disk usage on disposable exFAT and APFS volumes, including many small files, metadata and partial copies. Do not induce a disk-full condition on a working volume. Do not assume the 0.2.1 root cause is known.

### exFAT names, fixed in 1.0.0 (8)

The owner installed 1.0.0 (7) and Publish to an exFAT SSD stopped with **Incompatible exFAT name** for a track whose visible name is harmless. The old check used CharacterSet.controlCharacters, which includes invisible format characters such as U+200B, and also refused characters only Windows forbids. The exact character in that file is unknown. macOS keeps all of these on exFAT. Real limits found on an image: private-use characters U+F0xx are changed, and names equal except for case collide. A leading U+FEFF is lost when macOS lists a folder, on any volume. [Preflight.swift](Sources/Core/Preflight.swift) now asks the volume and reports every problem at once. Do not rename user files automatically, DJ databases refer to them by path.

### exFAT finding

Separate from the 0.2.1 space error: on a synthetic exFAT image, exclusive rename and atomic swap returned ENOTSUP. Versions 0.2.2 to 0.2.4 finalize an SSD publication with an exclusive rename, so publishing to exFAT should fail after the full copy. This follows from the system call result and was not reproduced with the app. 1.0.0 (7) falls back to an ordinary rename after checking that the target is absent. The fallback passed simulated tests and a round trip on a real exFAT image, not yet a physical SSD. The 0.2.1 error remains unexplained.

## Build and verification constraints

Use **only Xcode MCP** for builds and tests. Reuse an existing connection and workspace to avoid repeated permission prompts. List workspaces, select the app worktree's `RBSync.xcodeproj`, shared scheme `RBSync`, destination My Mac. Use `BuildProject` and `RunAllTests` with that workspace ID. If MCP is unavailable, report the blocker. No xcodebuild, SwiftPM or CLI test harness fallback. The general contributor instructions describe other workflows.

Use synthetic data in isolated temporary directories only. Never inspect, modify or disconnect production media, run a live sync, or launch real DJ apps against user libraries. For SMB testing use only the explicitly approved codex test folder and a unique subfolder. Hardware tests require disposable devices and coordination with the owner.

The owner approved small temporary disk images for the tests on 2026-12-22. Six tests stay opt-in. To run them, temporarily add `RB_DISK_IMAGE_TESTS=1` to the scheme's TestAction and revert it afterwards. `testVolumeIdentityOnARealMount` still skips because macOS reports no internal/external value for images.

Running the shared scheme uses the isolated profile `RB_SYNC_PROFILE=Development`. Keep that variable. Without it a development build opens the owner's real preferences and could sync real libraries. Set synthetic paths in the profile and point `app-rekordbox` to a stand-in app whose name contains rekordbox.

**Last run:** 99 tests, 98 passed, 0 failed, 1 skipped, disk images enabled, Xcode MCP, 1.0.0 (9), 2026-12-23. The tests exercise the core directly. The app was also run with synthetic data, see [V1.md](V1.md). Not exercised by hand: **Open Anyway**, the suppression box, expanded categories, offline launch and the RB and T3 launchers. Background clicks do not reach sheets while the window is on another Space, so this needs the owner or a free screen. Hardware disconnects, GUI mount notifications, power loss and physical exFAT disks remain unverified.

SSD behavior is described under [transfer controls](README.md#transfer-controls) and [SSD recovery](ARCHITECTURE.md#ssd-copy-recovery). The app deliberately leaves partial files alone. After journal recovery use Status and explicitly resume if offered.

### Build the release candidate

**Current package**, built 2026-12-23 from `0081633`: `../RB-Sync-Installer-1.0.0-build8.zip`, SHA-256 `ede33dfab755f9b1130f5e807c3b4808914a55a5862b0109fc52512961f32c8c`. 1.0.0 (8), universal, minimum macOS 12, no entitlements, signed like the previous one, not notarized. A byte search finds no user name or home path. The Release rb-sync published, verified and pulled tracks with invisible and special characters over an exFAT image on arm64 and under Rosetta. The owner installed it on two Macs on 2026-12-23, published about 155 GB to a physical exFAT SSD, verified it, imported it on the second Mac and verified it there. See [V1.md](V1.md).

**Do not distribute (7) or older.** Their debug symbols contain local build paths with the user name. The earlier note about no personal paths was wrong: plain `strings -a` skips the symbol table on macOS. Search the raw bytes with `LC_ALL=C grep -aci` instead. Release now links with `-Wl,-S`.

Previous package, 2026-12-22 from `91e0d4a`: `../RB-Sync-Installer-1.0.0.zip`, SHA-256 `d5394baf579b59c0413a220bd401bb2d8d208844e019a9407a16e1475b075da0`. Universal, minimum macOS 12, 1.0.0 (7), no entitlements. Apple Development signed with the 0.2.4 certificate, not notarized. The Release rb-sync completed init, push, pull and verify with synthetic data on arm64 and under Rosetta. The owner installed it and reported the exFAT name error.

To repeat it:

1. Start from a clean tree. Temporarily set the scheme's LaunchAction to Release. Close and reopen the workspace through Xcode MCP after editing the project file. Otherwise Xcode may build with the old settings. For local signing, temporarily set the identity and team in the project's Release configuration. Use the certificate that signed the 0.2.4 package. Never commit either change.
2. Build with `BuildProject`. Release does not set ONLY_ACTIVE_ARCH, and ARCHS resolves to arm64 and x86_64. Confirm the result with `lipo -archs` for the installer, the app, all three launchers and rb-sync.
3. Check the signatures, minimum macOS 12, the version and embedded personal paths with a raw byte search. Package with ditto next to the older archives, record the SHA-256 here, then revert the temporary changes.
4. Launch the packaged app only in an isolated profile. Installing it needs a separate approval.

The previous private archive is `../RB-Sync-Installer-0.2.4.zip`. SHA-256 `6a290f4455d1a302265c1f0528133024aeb3fcd69e0f81d61ebe18dea3b1e933`. Apple Development signed, not notarized. Public distribution needs Developer ID signing and notarization. A Developer ID Application certificate is now in the keychain of the M5 Mac but has not been used for RB Sync.

### Publication

- [RELEASE-NOTES.md](RELEASE-NOTES.md) is the release text. Suggested form: a GitHub prerelease, because Intel, macOS 12 and 13 and NAS interruptions are untested.
- The website update is on local branch `codex/website-1.0`, based on `codex/rb-sync-website`, in the linked worktree `.build/website-1.0`. The live site is served from `gh-pages`, built with `npm run build:pages`. The download list comes from GitHub releases.
- Pull request 1 was merged to main on 2026-12-23 as `93bf8c2`. Its tree equals the tested branch.
- Developer ID build of (9) from that tree: `../RB-Sync-Installer-1.0.0-build9-unnotarized.zip`, SHA-256 `bbfa33dd5c931b0db47d37c337a28786da5f505b65acd697ed4b3c3a09b65300`. Universal, minimum macOS 12, hardened runtime, secure timestamps, no entitlements, no private paths in the raw bytes. Superseded by the notarized file below. Its rb-sync refused to transfer while rekordbox was open and completed a synthetic round trip on arm64 and under Rosetta after it was closed.
- For that build the Release configuration temporarily had `CODE_SIGN_IDENTITY = "Developer ID Application"`, the team, `ENABLE_HARDENED_RUNTIME = YES` and `OTHER_CODE_SIGN_FLAGS = "--timestamp"`. Edit configuration `...0002`, not the first match in the file, then reopen the workspace. Check the flags with `codesign -dvv`.
- **Release file:** `../RB-Sync-Installer-1.0.0-rc.1.zip`, 4,498,007 bytes, SHA-256 `d46ccc2de2360b2a93ec0296d179183b2eca1058ac3f22d3516004241f18ff3d`. Notarized by Apple on 2026-12-23 and stapled. Gatekeeper accepts the installer and all four embedded apps as Notarized Developer ID with a quarantine flag set. No private paths in the raw bytes. Version (9) from this file replaced (8) on the M5 and opened with the existing settings intact. The installer window itself was not exercised.
- Notarization uses the account signed in to Xcode, no password and no API key, by the owner's choice. The app from Xcode MCP was wrapped in an `.xcarchive` and uploaded with `xcodebuild -exportArchive` (method developer-id, destination upload, manual signing). `xcodebuild -exportNotarizedApp` returned the stapled app. This is distribution only. Builds and tests stay in Xcode MCP.
- **Released 2026-12-23** as GitHub prerelease `v1.0.0-rc.1` on `93bf8c2`, approved by the owner. The public download matches the SHA-256 above and Gatekeeper accepts it.
- The pre-push hook rejects merge commits created by GitHub because their committer is GitHub's own noreply address. Rebase local work onto the last pushed commit of the branch instead of skipping the hook.
- Homebrew: the tap [homebrew-rb-sync](https://github.com/JoKeks2023/homebrew-rb-sync) installs the release ZIP as a cask. Local clone in `.build/homebrew-rb-sync`. After each release update `version`, `sha256` and its README, then test with `--appdir` pointing to a temporary folder. Remove the livecheck skip with the first stable release.
- The website was deployed on 2026-12-23 as `40b1444` on `gh-pages`, built from `codex/website-1.0` at `b189b55`. The live pages were checked. In zsh write `"${commit}:refs/heads/gh-pages"`, because `$commit:r` is a modifier and garbles the refspec. Every publication needs the owner's approval.

## Code map and remaining v1 work

| Area | Start here |
| --- | --- |
| Snapshot protocol, publication locks, SHA-256, restore and recovery | [Sync.swift](Sources/Core/Sync.swift) and [architecture](ARCHITECTURE.md) |
| SSD identity, block comparison and staging | [ExternalSSD.swift](Sources/Core/ExternalSSD.swift) and [SSD recovery](ARCHITECTURE.md#ssd-copy-recovery) |
| SwiftUI, menu bar, mount events, scheduled publication and launch | [Desktop.swift](Sources/App/Desktop.swift), [DockTarget.swift](Sources/Core/DockTarget.swift) |
| Music path check and report | [TrackPaths.swift](Sources/Core/TrackPaths.swift), [PathReport.swift](Sources/App/PathReport.swift), [TrackPathTests.swift](Tests/TrackPathTests.swift) |
| Flushes, clones, exFAT rename fallback | [LocalVolume.swift](Sources/Core/LocalVolume.swift), [VolumeTests.swift](Tests/VolumeTests.swift) |
| Development profile | [Profile.swift](Sources/App/Profile.swift) |
| Progress and launch cache | [TransferProgress.swift](Sources/Core/TransferProgress.swift), [QuickScan.swift](Sources/Core/QuickScan.swift) |
| Storage | [Storage.swift](Sources/Core/Storage.swift), [SMB.swift](Sources/Core/SMB.swift), [Rclone.swift](Sources/Core/Rclone.swift), [DriveAPI.swift](Sources/Core/DriveAPI.swift), [CloudLogin.swift](Sources/Core/CloudLogin.swift) |
| Installer and tests | [Installation.swift](Sources/Core/Installation.swift), [installation guide](INSTALLATION.md), [SyncTests.swift](Tests/SyncTests.swift) |

Read [V1.md](V1.md) and [TWO-MAC-TEST.md](TWO-MAC-TEST.md) before release work. The path check reads a rekordbox XML export because the rekordbox database is encrypted. It is only as current as that export and does not prove playback. Test an already exported disposable USB on the other Mac for Sync Manager recognition and incremental updates. Real SMB faults, independent Mac compatibility, cloud authentication and distribution validation remain open. Treat [spec.md](spec.md) as the original design brief. The code and tested revision define current behavior.
