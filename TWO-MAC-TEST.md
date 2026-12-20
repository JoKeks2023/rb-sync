# Gig Mac → Studio Mac → Gig Mac

Use disposable macOS accounts and synthetic libraries only. Keep the production SSD, NAS and real DJ libraries out of the test. Stop at the first discrepancy and preserve both copies. Use labels A and B in shared results.

## Prepare

1. Install the same build and the three sibling launchers on both Macs. Quit older copies. Disable automatic publication and sync on connect for the first trip.
2. On A, prepare a small test playlist with known audio, a cue, a loop, artwork and a beatgrid in each DJ application under test. Include a shared track, a Unicode filename and an empty folder. Record expected track counts and cue times.
3. Match application versions, media folder names and absolute track paths on B. RB Sync does not rewrite database paths. Quit all DJ apps on both Macs. Keep an independent copy of the test set.

## First trip

1. A selects **External SSD…**, creates an empty subfolder and publishes. Run **Verify**, record the HEAD prefix and eject using the app. Wait for confirmation before unplugging.
2. B selects that same folder, configures empty destinations and pulls. Verify the same HEAD. Eject. Open each DJ application locally, play the shared track and check every expected cue, loop and grid.
3. On B change a cue and add a track, then quit both DJ apps. Reconnect, publish, verify and eject. On A pull and verify. Check the edited cue and the new track in the DJ apps.
4. Repeat with a deliberately different disposable library on B. Normal Pull must refuse conflicting replacement. Only after reviewing all destinations, use **Import latest…**. Check the retained adjacent backups contain B's previous files. This is a replacement operation.
5. Enable **Sync on connect** after the manual round trip. Test a new edit on one Mac, then independent edits on both. The first should transfer. Diverging edits must remain available for manual review. Check that a different disk with the same label never triggers a transfer.

## Results

| Check | A | B |
| --- | --- | --- |
| Revision, macOS, CPU, DJ versions | | |
| Track count, total bytes, free space | | |
| Initial publish / pull / Verify times | | |
| HEAD and checksum verification | | |
| Playback, artwork, cue, loop, beatgrid | | |
| Eject, reconnect, unchanged launch time | | |
| Return trip and conflicting edits | | |
| Backup inspection and recovery | | |

For interrupted transfers, keep the original paths and state, reconnect the original disk and use **Status**. Follow the [recovery guide](ARCHITECTURE.md#recovery). Do not remove locks or journals to force another run.
