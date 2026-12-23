# RB Sync 1.0.0 · Draft release notes

**Not released.** This draft describes the source, not a published build. Check every statement against the final package before use.

## New since 0.2.4

- **Music paths.** Before opening rekordbox or Traktor, RB Sync checks whether the referenced tracks exist on this Mac. rekordbox needs a current XML export. See [Music paths before launch](README.md#music-paths-before-launch).
- **Clearer conflicts.** Messages name the folders that changed and say when a simple Pull is enough.
- **Status** reports a different absolute media path on another Mac, an existing publication lock and retained local backups.
- **Safer commits.** Data is flushed to disk before each commit point. Damaged index or state files stop the app instead of being replaced.
- **exFAT publication.** Finalization no longer depends on a rename call that exFAT rejects.
- **File names on exFAT.** Names with special or invisible characters are no longer rejected. They are stored unchanged.
- **All problems at once.** Unreadable files, links and unusable names are listed together before anything is copied.
- **Less copying.** Unchanged tracks are cloned between local APFS folders.
- Finder's `.DS_Store` files no longer cause conflicts. A pending automatic publication survives an app restart.

## Before updating

Update both Macs before publishing. Keep an independent backup. Existing repositories and settings stay in place.

## Known limits

- Edit on one Mac at a time. There is no database merge.
- The path check is as current as the XML export. It confirms that files exist, not that they play. RB Sync never rewrites database paths.
- Google Drive, OneDrive and rclone are beta. Cloud files are not end-to-end encrypted by RB Sync.
- Pull needs local APFS folders. A whole volume cannot be a destination.
- History and local backups are never deleted automatically.

## Not yet verified on hardware

Two separate Macs, physical SSDs including exFAT, real SMB interruptions, incremental USB updates in rekordbox Sync Manager, Intel, macOS 12 and 13, and live cloud accounts. Supported DJ versions are undecided until those tests are done.
