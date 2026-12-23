<!-- Draft, not released. Everything below this comment is the GitHub release text. The website shows it as plain text, so avoid bold text and links. Check it against the final package. -->
RB Sync copies a complete rekordbox and Traktor setup, including music, from one Mac to another. This is the first public build and a preview. Keep an independent backup and test playback before a gig.

What it does

- Saves the whole setup as one version on an external SSD or a NAS share. The other Mac loads it as a local copy.
- Copies only changed files after the first transfer and checks every file with SHA-256.
- Resumes an interrupted SSD copy after reconnecting the same disk to the same Mac.
- Keeps the history. Replaced folders stay next to the new ones as RB-Backup folders.
- Checks before opening rekordbox or Traktor whether the referenced tracks exist on this Mac. rekordbox needs a current XML export for this.
- Lists unreadable files, links and names the disk cannot store together before anything is copied. Files are never renamed.
- Stops with a conflict if both Macs changed. Nothing is merged or overwritten silently.

Install

1. Quit RB Sync from its menu bar if it is running.
2. Unzip the download and open RB Sync Installer.
3. Choose the Dock items and click Installieren. The apps go to Applications/RB Sync in your home folder.

Update both Macs before publishing. Existing repositories and settings stay in place.

Known limits

- Edit on one Mac at a time.
- Music must have the same folder path on both Macs. RB Sync never rewrites database paths.
- The path check confirms that files exist, not that they play.
- Google Drive, OneDrive and rclone are beta. RB Sync does not encrypt files on the SSD, the NAS or in the cloud.
- Pull needs local APFS folders. A whole volume cannot be a destination.
- History and local backups are never deleted automatically.

Tested so far

- Automated tests with synthetic data, including real exFAT and APFS disk images.
- One transfer of a real library between two Macs over an exFAT SSD.

Not tested yet

- Intel Macs, macOS 12 and 13, real NAS interruptions, live cloud accounts and incremental USB updates in rekordbox Sync Manager.
