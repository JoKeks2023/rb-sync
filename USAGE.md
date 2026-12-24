# Usage

Set RB_REPO in each terminal. These examples use a disposable library. Without overrides the library is ~/Library/Pioneer/rekordbox and state is ~/Library/Application Support/RBSync. Keep one stable state directory per local library and repository.

    export RB_REPO="/Volumes/Example/LibrarySnapshots"
    export RB_LIBRARY="$HOME/TestLibrary"
    export RB_STATE="$HOME/TestState"

1. On Mac A, populate the test library, run `rb-sync init` once and then `rb-sync push`.
2. On Mac B, start with an absent or empty test directory and run `rb-sync pull`.
3. Before opening rekordbox, run `rb-sync sync`. Wait for success. Close rekordbox and wait for writes to stop before running `rb-sync push`. Confirm success before switching Macs.

`status` runs pending recovery first and can move folders back. Otherwise it prints base and HEAD. `history` lists published IDs newest first. Sync publishes local changes when current and pulls when behind. A conflict requires manual review. Save both versions independently. `rb-sync restore <id>` explicitly replaces the local library, keeping the previous directory beside it as RB-Backup-*. Restoring an older snapshot prepares a local change. Push to publish it as a new revision.

Exit codes are 0 for success, 1 for operational errors, 2 for usage, 3 for process checks, 4 for conflicts, 5 for space or quota errors, 6 for recovery, damaged state or uncertain publication, 7 for local verification differences, a changing baseline or music path problems and 10 for music paths that could not be verified. On failure keep rekordbox closed, check the mount and permissions, inspect backups and retry when safe. Never initialize over an unavailable repository.

## Compare devices

Run `rb-sync verify` on each Mac, then `rb-sync status`. Verify compares the complete local setup and all files used by the current NAS version against the manifest. Status reads the latest device receipts. They do not prove present-day equality on an offline device. A normal sync validates local data and transferred files, then records the local match. Idle Macs do not send heartbeats.

Always use a separate local state folder for each device. Copying state between Macs duplicates their device identifier and causes them to overwrite one another’s receipt. A receipt contains a random identifier in its filename, a snapshot ID, checksum, check time and result. It also holds one digest per media folder path, combined with the repository ID. Status uses it to report that a folder has a different absolute path on another Mac. The path itself is not stored, but someone with the repository could confirm a guess.

## Music paths

`rb-sync paths` checks the tracks referenced by the local DJ libraries. It is read-only and needs no repository. It reads `RB_LIBRARY`, `RB_TRAKTOR3`, `RB_TRAKTOR4` and `RB_MEDIA`. Set `RB_XML` to a rekordbox XML export, or save it as `rekordbox.xml` at the top of a media folder. The output lists private paths. Review it before sharing.

## Media

Set `RB_MEDIA` to a colon-separated list of absolute folder paths before the first publish, for example `export RB_MEDIA="/Volumes/DJ/Tracks:/Volumes/DJ/Samples"`. Set the same folder names on every Mac, keeping absolute paths identical for rekordbox. The CLI does not load desktop folder preferences. Use the same configuration when sharing state.

## Traktor

Optionally export `RB_TRAKTOR3` and/or `RB_TRAKTOR4` with absolute paths to separate Traktor root directories. Keep RB_LIBRARY configured for rekordbox. Close both applications. Use a single RB_MEDIA list for all profiles. Select existing collection roots on the publishing Mac and empty destinations on the receiving Mac. Use push to add a version to an existing setup. Never share a root between versions.

## Read the rekordbox library (prototype)

`Scripts/rekordbox_read.py` reads the encrypted rekordbox 6/7 database without a manual XML export. It is separate from the app and tested with synthetic data only.

```sh
python3 -m venv .build/reader
.build/reader/bin/pip install pyrekordbox
.build/reader/bin/python Scripts/rekordbox_read.py ~/Library/Pioneer/rekordbox
.build/reader/bin/python Scripts/rekordbox_read.py ~/Library/Pioneer/rekordbox --xml /Volumes/DJ/Tracks/rekordbox.xml
```

The first run lists the folders your tracks live in, ready to select as shared media folders. With `--xml` it also writes tracks, playlists, cues, loops and beatgrids as a rekordbox XML. Saved as `rekordbox.xml` at the top of a synced media folder, it also feeds the music path check. Load the same file into djay Pro.

Close rekordbox first. The script works on a temporary copy of the database and never writes to the library. An existing XML is only replaced if this script created it. Smart playlists and streaming tracks are left out and counted. The database key is not in this repository. It comes from the installed pyrekordbox package or from `RB_DB_KEY`.

Run the test with `.build/reader/bin/python Scripts/rekordbox_read_test.py`.
