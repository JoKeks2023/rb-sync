# RB Sync – Product & Technical Specification

**Project:** RB Sync  
**Type:** macOS application / CLI  
**Status:** Initial specification  
**Platform:** macOS (Apple Silicon and Intel)  
**Language:** English for code, documentation and UI

## 1. Vision

RB Sync is an open-source tool for synchronizing complete AlphaTheta / Pioneer DJ rekordbox libraries between multiple Macs using a central NAS or SMB network share.

The user maintains a local copy of the rekordbox library on each Mac. RB Sync transfers complete, consistent snapshots between devices.

The application must preserve all rekordbox data without attempting to interpret or modify proprietary database files.

The user normally works on only one Mac at a time. Devices may be offline or powered off for extended periods.

## 2. Core requirements

- Synchronize complete rekordbox library directories.
- Keep a local working copy on every Mac.
- Use a central NAS share as synchronization repository.
- Support SMB-mounted network shares.
- Support multiple Macs.
- Detect whether rekordbox is running.
- Never synchronize a database while rekordbox is running.
- Preserve all files, metadata and directory structures.
- Maintain snapshot history.
- Detect outdated devices and conflicting versions.
- Provide safe rollback.
- Never silently overwrite a newer library version.

## 3. rekordbox directory

Default source directory:

`~/Library/Pioneer/rekordbox/`

The entire directory must be treated as an opaque data structure.

Relevant observed contents include:

- master.db
- master.backup.*.db
- datafile.edb
- datafile.backup.edb
- ExtData.edb
- ExtData.backup.edb
- masterPlaylists6.xml
- automixPlaylist6.xml
- networkAnalyze6.db
- networkRecommend.db
- product.db
- residentmaneger
- share/PIONEER/Artwork/
- share/PIONEER/USBANLZ/

Do not assume that files ending in `.db` are SQLite databases. The observed master.db does not have a standard SQLite header.

Do not selectively synchronize database files in the initial implementation. Synchronize the complete directory.

## 4. Architecture

Three logical components:

### A. Local working copy

The actual rekordbox directory remains at its original macOS location.

RB Sync must not require rekordbox to use a custom database location.

### B. Central repository

Example NAS layout:

`DJ-Library/`

    repository.json
    HEAD.json
    snapshots/
        <snapshot-id>/
            library/
            manifest.json
            COMPLETE
    devices/
        <device-id>/
            state.json
    quarantine/
    logs/

Each snapshot is immutable after publication.

### C. Local RB Sync state

Store application metadata separately from the rekordbox directory, for example:

`~/Library/Application Support/RBSync/`

Store:
- Device ID
- Last successfully synchronized snapshot ID
- Last known repository head
- Local operation state
- Diagnostic logs

Never put application metadata inside the rekordbox directory.

## 5. Synchronization protocol

Use a snapshot-based transfer system.

### Startup

1. Check that the NAS repository is accessible.
2. Check whether rekordbox is already running.
3. Read the current repository HEAD.
4. Compare the remote snapshot with the device's last synchronized snapshot.
5. If the remote has a newer snapshot, download it into a staging directory.
6. Verify the complete snapshot using its manifest and SHA-256 checksums.
7. Preserve a local rollback copy.
8. Replace the local rekordbox directory only after successful verification.
9. Record the new base snapshot ID.
10. Allow rekordbox to start.

If the repository cannot be reached, fail safely and explain why the current library may be outdated. An explicit offline override may be considered later, but must never silently create an independent version.

### Shutdown / Publish

1. Detect that rekordbox has exited.
2. Ensure no further database writes are in progress.
3. Create a complete local snapshot in a staging directory.
4. Generate a manifest containing relative paths, file sizes and SHA-256 checksums.
5. Transfer the snapshot to a temporary NAS location.
6. Verify the transferred snapshot.
7. Publish the snapshot only after all data has been transferred successfully.
8. Update HEAD using a compare-and-swap operation against the previously observed HEAD.
9. Update the device state.
10. Retain previous snapshots according to configured retention rules.

Never modify or delete the current repository HEAD before the new snapshot is fully verified.

## 6. Conflict handling

RB Sync must not merge proprietary rekordbox database files.

Use snapshot ancestry:

- Each snapshot contains a parent snapshot ID.
- Each device remembers its last successfully synchronized snapshot.
- Publishing is only allowed if the repository HEAD still matches the device's expected parent.
- If the remote HEAD has advanced, abort publication.
- Preserve both versions.
- Display a clear conflict notification.
- Offer explicit recovery options.

Never automatically choose a winner based solely on modification timestamps.

## 7. Data safety

- Use temporary directories for all transfers.
- Verify SHA-256 checksums.
- Use atomic local directory replacement where possible.
- Never delete the only known-good copy.
- Keep automatic local backups.
- Preserve file permissions and relevant filesystem metadata.
- Do not modify original database contents.
- Never perform a destructive operation while rekordbox is running.
- Handle interrupted transfers and NAS disconnections.
- Support recovery after application crashes or Mac shutdowns.

For network shares, use a completion marker written last. Do not assume that directory renames or SMB operations are universally atomic.

## 8. Process detection

Implement reliable rekordbox process detection.

Before any operation that replaces or snapshots the active library, verify that rekordbox has exited.

If rekordbox is running:
- Do not transfer or replace the library.
- Show a clear status.
- Retry after process termination.

Do not rely exclusively on a fixed process name without testing actual rekordbox versions on macOS.

## 9. User interface

Initial version should prioritize a reliable CLI.

Suggested commands:

`rb-sync init`

Initialize the repository.

`rb-sync status`

Display local and remote versions.

`rb-sync pull`

Download the latest snapshot.

`rb-sync push`

Publish the local snapshot.

`rb-sync sync`

Perform the appropriate synchronization operation.

`rb-sync history`

List available snapshots.

`rb-sync restore <snapshot-id>`

Restore a previous snapshot.

The CLI should produce readable, detailed output and meaningful exit codes.

A graphical macOS application and menu bar integration can follow in a later release.

## 10. Technology

Evaluate a native Swift implementation first.

Potential components:
- Swift
- Foundation
- FileManager
- CryptoKit for SHA-256
- Process for process detection
- Structured JSON manifests
- macOS LaunchAgent for optional background monitoring

Avoid unnecessary third-party dependencies.

The implementation must support both Apple Silicon and Intel Macs.

## 11. Testing

Create automated tests for:

- Initial repository setup
- First synchronization
- Normal synchronization between two devices
- Offline device returning after several days
- Interrupted upload
- Interrupted download
- NAS disconnection
- rekordbox running during synchronization
- Corrupted snapshot
- Conflicting snapshots
- Rollback
- Missing files
- Large libraries
- macOS permissions

Use synthetic test directories. Never test destructive operations on a real rekordbox library.

## 12. Documentation

Create:
- README.md
- INSTALLATION.md
- USAGE.md
- ARCHITECTURE.md
- CONTRIBUTING.md
- LICENSE

Document that RB Sync is an independent community project and is not affiliated with AlphaTheta or Pioneer DJ.

Explain the risks of synchronizing proprietary rekordbox databases and clearly document the single-writer requirement.

## 13. Development philosophy

Reliability comes before convenience.

Do not:
- Modify proprietary database formats.
- Attempt automatic database merging.
- Synchronize live database files.
- Delete old snapshots prematurely.
- Assume that a successful file copy means a valid library.
- Silently overwrite conflicting data.

Build a safe, testable synchronization engine first. Add automation and UI only after the synchronization protocol is reliable.

## 14. MVP acceptance criteria

The first release is successful when:

1. Mac A can publish a complete rekordbox snapshot.
2. Mac B can retrieve and restore that snapshot.
3. Hot Cues, Playlists, Beatgrids and other library information survive the transfer.
4. Mac B can make changes and publish a newer snapshot.
5. Mac A can retrieve the newer snapshot.
6. Interrupted transfers never destroy the previous valid snapshot.
7. Conflicts are detected instead of silently overwritten.
8. Both Intel and Apple Silicon Macs are supported.

**Primary objective:** Make switching between two Macs feel like using one continuous rekordbox library.
