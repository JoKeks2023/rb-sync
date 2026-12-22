# RB Sync maintainer handoff

Start here if taking over the local v1 work. The next proposed software task is pre-launch track path validation. See [CLAUDE.md](CLAUDE.md) for the starting points and constraints. Hardware validation of 0.2.4 is separate. The product goal is the same usable DJ setup on a gig Mac and a studio Mac, including rekordbox, Traktor Pro 3 and 4 and shared media. Communicate with the owner in German.

## Find the right checkout first

- The app lives on local branch `codex/v1-prep` in the linked worktree `.build/v1-prep` under the outer checkout. The outer checkout is a separate website branch with uncommitted changes. Leave it intact. Run `git worktree list`, then check `git status -sb` and `git log -5 --oneline` inside the app worktree. Do not clean the outer build directory. It contains the app worktree and private packages.
- The latest tested app is **0.2.4 (6)** at `dca8fd1`. The resume feature landed in `376771c`, version 0.2.2 (4). `2ff0f48` is the 0.2.1 installer revision. Use `git show 2ff0f48:Sources/Core/Sync.swift` for comparison without switching branches. A fresh clone of JoKeks2023/rb-sync may lack this local work.
- Local v1 preparation only. Do not push, merge, publish a release, replace an installation or distribute a development-signed build by default. Windows is deferred. Keep macOS 12 as the deployment target, with macOS 13.7.7 and 27 as priority systems.
- Before **every** commit, push or merge follow [CONTRIBUTING](CONTRIBUTING.md). Check the diff, staged files, author and committer aliases, GitHub noreply addresses, binaries and history being shared. Run `git diff --cached --check` and `.githooks/check`. Keep personal paths, disk labels, hostnames, raw logs, credentials, signing identities and libraries out of Git.

## Current incident and safe next step

The other Mac ran **0.2.1**, selected **Sync** with an exFAT SSD, saw a disk-full/quota error and then **Base none · HEAD empty**. Free space was reported on both volumes. The owner supplied approximate aggregate sizes before and after the run. For incident work only, see the optional local note `.build/ssd-context.md` if present. Keep it out of Git. The failed operation and underlying system error are still unknown. No reproduction yet.

- With no local base and no published HEAD, Sync takes the publish path if local data qualifies. HEAD empty describes the selected repository. It does not prove that the SSD is empty or that the source was lost. Confirm the selected repository and whether the user chose External SSD or a regular folder on that disk. Only External SSD skips a full local payload stage.
- 0.2.1 has no Resume button or durable copy record. Its normal error path tries to remove an incomplete unpublished upload. Space seen afterwards may have been reclaimed. 0.2.2 cannot resume that earlier attempt. Keep the original data, repository, backups and state intact. Never empty the disk, manually promote a snapshot, delete a lock or use Restore as a diagnostic.
- The aggregate figures are already known. Avoid requesting them again. Avoid collecting paths or personal screenshots. Check whether a completed version was expected on this disk. If yes, resolve the repository identity before any new publish. Keep DJ apps closed. Status can perform recovery and is not a read-only diagnostic.
- In 0.2.1 and 0.2.2 the preflight error gives required and available bytes. The generic runtime message combines ENOSPC, EDQUOT and Cocoa out-of-space errors. It cannot identify the failing volume. exFAT allocation rounding is a hypothesis. The old estimate adds 4 KiB per entry and a 16 MiB reserve per device. Also evaluate metadata, temporary writes and local staging. Separately test synthesized permissions and metadata copying on exFAT because local verification compares modes.
- The 0.2.3 (5) source adds VolumeLayout, phase-specific WriteContext diagnostics and tests in SyncTests.swift. The allocation unit is measured separately for each destination. A resumed copy credits allocated blocks. Review [space accounting](ARCHITECTURE.md#recovery) and check the test status below before handing out a build.
- Compare estimates with actual disk usage on disposable exFAT and APFS volumes, including many small files, metadata and partial copies. Do not induce a disk-full condition on a working volume. Do not assume the 0.2.1 root cause is known.

## Build and verification constraints

Use **only Xcode MCP** for builds and tests. Reuse an existing connection and workspace to avoid repeated permission prompts. List workspaces, select the app worktree's `RBSync.xcodeproj`, shared scheme `RBSync`, destination My Mac. Use `BuildProject` and `RunAllTests` with that workspace ID. If MCP is unavailable, report the blocker. No xcodebuild, SwiftPM or CLI test harness fallback. The general contributor instructions describe other workflows.

Use synthetic data in isolated temporary directories only. Never inspect, modify or disconnect production media, run a live sync, or launch real DJ apps against user libraries. For SMB testing use only the explicitly approved codex test folder and a unique subfolder. Hardware tests require disposable devices and coordination with the owner.

**0.2.4 build verified.** Xcode MCP built the shared scheme. New synthetic tests cover allocation rounding and overflow, exFAT preflight, local state recovery and nested quota versus local write failures.

Version 0.2.4 retains the SSD publish request until commit, verifies drive identity periodically and checks the write reserve. See [transfer controls](README.md#transfer-controls-in-024) and [SSD recovery](ARCHITECTURE.md#ssd-copy-recovery). Check pause, manual stop, reconnect, idle sleep, stall warnings and local diagnostics on disposable hardware. The app deliberately leaves partial files alone. After journal recovery use Status and explicitly resume if offered. The exFAT regression test needed direct directory enumeration because Foundation omitted an unexpected companion file.

Last run at the tested revision passed **62/62** XCTest cases via Xcode MCP. The resume tests simulate detachment, corrupted blocks, remount, interrupted pull, first publish, confirmed import and concurrent HEAD changes. They exercise the core directly. Hardware disconnects, GUI mount notifications, power loss and real exFAT behavior remain unverified.

Private archive relative to this worktree: `../RB-Sync-Installer-0.2.4.zip`. SHA-256 `6a290f4455d1a302265c1f0528133024aeb3fcd69e0f81d61ebe18dea3b1e933`. Installer, app and three launchers verified for arm64 and x86_64, Apple Development signed, minimum macOS 12, no notarization. The committed project uses local ad hoc signing. Keep any distribution configuration outside committed changes.

## Code map and remaining v1 work

| Area | Start here |
| --- | --- |
| Snapshot protocol, publication locks, SHA-256, restore and recovery | [Sync.swift](Sources/Core/Sync.swift) and [architecture](ARCHITECTURE.md) |
| SSD identity, block comparison and staging | [ExternalSSD.swift](Sources/Core/ExternalSSD.swift) and [SSD recovery](ARCHITECTURE.md#ssd-copy-recovery) |
| SwiftUI, menu bar, mount events, scheduled publication and launch | [Desktop.swift](Sources/App/Desktop.swift), [DockTarget.swift](Sources/Core/DockTarget.swift) |
| Progress and launch cache | [TransferProgress.swift](Sources/Core/TransferProgress.swift), [QuickScan.swift](Sources/Core/QuickScan.swift) |
| Storage | [Storage.swift](Sources/Core/Storage.swift), [SMB.swift](Sources/Core/SMB.swift), [Rclone.swift](Sources/Core/Rclone.swift), [DriveAPI.swift](Sources/Core/DriveAPI.swift), [CloudLogin.swift](Sources/Core/CloudLogin.swift) |
| Installer and tests | [Installation.swift](Sources/Core/Installation.swift), [installation guide](INSTALLATION.md), [SyncTests.swift](Tests/SyncTests.swift) |

Read [V1.md](V1.md) and [TWO-MAC-TEST.md](TWO-MAC-TEST.md) before release work. Absolute music path checks including actual rekordbox references are outstanding. A matching tree alone cannot establish that tracks resolve. Test an already exported disposable USB on the other Mac for Sync Manager recognition and incremental updates. Real SMB faults, independent Mac compatibility, cloud authentication and distribution validation remain open. Treat [spec.md](spec.md) as the original design brief. The code and tested revision define current behavior.
