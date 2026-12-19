# Contributing

Enable hooks after cloning with `git config core.hooksPath .githooks`. Run `.githooks/check` and review all paths, content, binary assets, commit messages and author identities before every commit, push or merge. Use a public alias and GitHub noreply address. Never include personal paths, private hostnames, logs, database files or credentials. Pattern checks are incomplete. Fast-forward and hosted merges need separate review because local merge hooks can be skipped.

Run the XCTest suite in Xcode and `bash Scripts/integration.sh /path/to/rb-sync` with rekordbox and Traktor closed. Use synthetic data only. Test network faults on a disposable share.
