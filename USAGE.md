# Usage

Set RB_REPO in each terminal. These examples use a disposable library. Without overrides the library is ~/Library/Pioneer/rekordbox and state is ~/Library/Application Support/RBSync. Keep one stable state directory per local library and repository.

    export RB_REPO="/Volumes/Example/LibrarySnapshots"
    export RB_LIBRARY="$HOME/TestLibrary"
    export RB_STATE="$HOME/TestState"

1. On Mac A, populate the test library, run `rb-sync init` once and then `rb-sync push`.
2. On Mac B, start with an absent or empty test directory and run `rb-sync pull`.
3. Before opening rekordbox, run `rb-sync sync`. Wait for success. Close rekordbox and wait for writes to stop before running `rb-sync push`. Confirm success before switching Macs.

`status` runs pending recovery first and can move folders back. Otherwise it prints base and HEAD. `history` lists published IDs newest first. Sync publishes local changes when current and pulls when behind. A conflict requires manual review. Save both versions independently. `rb-sync restore <id>` explicitly replaces the local library, keeping the previous directory beside it as RB-Backup-*. Restoring an older snapshot prepares a local change. Push to publish it as a new revision.

Exit codes are 0 for success, 1 for operational errors, 2 for usage, 3 for process checks, 4 for conflicts, 5 for space or quota errors and 6 for recovery or uncertain publication. On failure keep rekordbox closed, check the mount and permissions, inspect backups and retry when safe. Never initialize over an unavailable repository.

## Media

Set `RB_MEDIA` to a colon-separated list of absolute folder paths before the first publish, for example `export RB_MEDIA="/Volumes/DJ/Tracks:/Volumes/DJ/Samples"`. Set the same folder names on every Mac, keeping absolute paths identical for rekordbox. The CLI does not load desktop folder preferences. Use the same configuration when sharing state.

## Traktor

Optionally export `RB_TRAKTOR3` and/or `RB_TRAKTOR4` with absolute paths to separate Traktor root directories. Keep RB_LIBRARY configured for rekordbox. Close both applications. Use a single RB_MEDIA list for all profiles. Select existing collection roots on the publishing Mac and empty destinations on the receiving Mac. Use push to add a version to an existing setup. Never share a root between versions.
