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

On a disposable SSD, test interrupted Publish and Pull separately with Sync on connect disabled. Start in 0.2.2 or later. Simulate an interruption during copying using synthetic data. Reconnect the original disk to the same Mac and check automatic resume with RB Sync open and again after restarting it. Confirm the previous HEAD or local setup stays intact until commit. Verify the final result. Record filesystem, allocation unit, logical bytes, file count and free space before and after each run. Repeat on APFS and exFAT. Never pull a cable on production storage.

For 0.2.4, also exercise Pause, Continue, Stop and manual Resume after relaunch. Check that a stopped copy does not restart on remount. Test a publication lock and an interruption just before HEAD changes. Review Status on both Macs. Confirm that diagnostics contain no paths and that clearing the log works. Check idle sleep protection and the 90-second warning with a disposable slow device. Preserve all partials until both Macs are accounted for.

For interruptions during final commit, keep the original paths and state, reconnect the original disk and use **Status**. Follow the [recovery guide](ARCHITECTURE.md#recovery). Do not remove locks or journals to force another run.

## Absolute paths before launch — planned, not yet implemented

- [ ] Use synthetic tracks on both Macs. Include a working reference, a missing track, a renamed volume, a different user home, spaces, accents and two files with the same basename. Keep a second copy with the same filename but a different checksum.
- [ ] Compare the exact absolute library and media paths on A and B. Matching folder names and file hashes alone cannot establish that the database references resolve.
- [ ] Validate the actual rekordbox track locations from a supported read-only database interface or a current rekordbox export. Distinguish an unavailable reference source from a successful check. Do not edit the database or silently relocate files.
- [ ] With DJ apps closed, run the pre-launch check after sync and before opening the app, including the offline launcher. Report counts and actionable examples for missing tracks, unavailable volumes and path mismatches. Keep personal paths out of shared reports.
- [ ] Reconnect the missing volume or correct the disposable paths, retry and confirm actual playback. Run synthetic regression tests through Xcode MCP.

## Previously exported USB device — hardware test pending

Use a separate, disposable USB stick. Never format or update a production stick during this check. Do not use the RB Sync repository disk as the export device.

1. On A, export a synthetic playlist to the USB stick through rekordbox Sync Manager. Record the rekordbox version, export format, track count, cue positions and file hashes. Eject safely. Complete the library transfer to B.
2. On B, connect the same exported stick. Check whether Sync Manager recognizes the existing library and playlist selection. Stop if it proposes initialization, replacement, deletion or a complete re-export. Record the prompt without identifying data.
3. If recognized, perform a no-change sync. Check whether unchanged audio files were rewritten by comparing timestamps, file sizes and hashes. Record database changes separately.
4. Add one synthetic track and change one cue on B. Sync the same playlist again. Record changed files, transferred bytes and elapsed time. Confirm that the new track and edited cue appear and unchanged media were retained.
5. Eject and reconnect on A. Verify playback and cue positions. Record whether incremental updates worked for the tested versions. Do not infer this from RB Sync's own checksums.
