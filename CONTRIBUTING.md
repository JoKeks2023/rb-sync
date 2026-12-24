# Contributing

Enable hooks after cloning with `git config core.hooksPath .githooks`. Run `.githooks/check` and review all paths, content, binary assets, commit messages and author identities before every commit, push or merge. Use a public alias and your own GitHub noreply address. Maintainers can allow further addresses of their own in their local clone with `git config --local --add rbsync.allowedEmail <address>`. Never write such an address into a file. Never include personal paths, private hostnames, logs, database files or credentials. Pattern checks are incomplete. Fast-forward and hosted merges need separate review because local merge hooks can be skipped.

Run the XCTest suite in Xcode and `bash Scripts/integration.sh /path/to/rb-sync` with rekordbox and Traktor closed. Use synthetic data only. Test network faults on a disposable share.

## Abrupt termination tests

Close DJ apps before testing. Build the CLI in Xcode. Run the following from the repository root with Python 3 and the path to the Xcode product.

```sh
python3 Scripts/fault_test.py /path/to/rb-sync
python3 Scripts/fault_test.py /path/to/rb-sync --smb /Volumes/Example/TestFolder
```

The optional directory must already exist on a mounted SMB share. The test creates a random temporary subdirectory there and two isolated local setups. It supplies all library, media, profile and state paths explicitly. It sends SIGKILL only to its own CLI children. A timing miss counts as a failure. The harness cleans up its own test directories on ordinary exit. If the mount vanishes, a temporary folder may remain.

The scenarios cover a partial upload, a held publication lock, a staged download, interruption between local swaps, recovery, conflicts and restore. These are process crashes on one Mac with two simulated devices. Filesystem caches survive. They do not establish power-loss durability or simultaneous cross-host behavior. Do not cut power to production devices or interrupt shared infrastructure.


## Incremental transfers

Run `python3 Scripts/delta_test.py /path/to/rb-sync` locally or append `--smb /Volumes/Example/TestFolder`. This uses two disposable profiles, a synthetic track and a playlist edit. It checks stored payload, both verification receipts and rollback.
