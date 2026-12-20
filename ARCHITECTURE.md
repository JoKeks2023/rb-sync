# Snapshot protocol

Each device keeps a UUID, repository UUID, base and full baseline manifest in local state. A local advisory lock serializes operations sharing that state. Publication compares repeated scans of the original, staging and remote copies. Each UUID directory stays unpublished until COMPLETE and a HEAD update under an exclusive directory lock. Readers follow HEAD and parent links. Only cooperating clients on storage supporting exclusive mkdir and atomic file replacement are supported.

Downloads verify source and staged trees before an exclusive rename or atomic directory swap. FileManager copies metadata. SHA-256 covers regular file bytes. Paths, empty directories, sizes and POSIX modes are compared. Links and special files are rejected. ACLs, extended attributes and timestamps are not independently verified. Network shares can synthesize permissions. RB Sync verifies remote paths, types, sizes and file hashes against the manifest, then restores ordinary POSIX modes on the local staging tree and rechecks the full tree before installation. Special permission bits are rejected on network transfers. Restrict access to the share independently of the local permissions.

Process checks use running application metadata and process paths at operation boundaries. They cannot prevent a launch during a copy. Keep rekordbox closed throughout. The desktop launcher waits for a successful pull. Background publication uses the same base check and publication lock as manual push. No automatic pruning. All history is retained. After interruption inspect state, HEAD, backups and orphan staging folders. Only remove a stale publish.lock after confirming all writers have stopped. A crash between replacement and state update may require explicit restore. Never promote incomplete folders manually.

Use trusted storage only. Snapshots and manifests contain private data in plaintext. Hashes detect corruption, not malicious replacements.

## Multiple roots

Media entries use a media/folder namespace alongside the library in one manifest. The engine verifies all folders before installation, then swaps media first and the library last. A failed swap triggers reverse-order recovery if the process check still permits it. A crash or process launch can interrupt this sequence. Inspect each folder and adjacent backups before resuming.

## Recovery

1. Keep both DJ applications closed. Mount the original share and local volumes. Keep the same library paths, media folder order and RB Sync state directory.
2. Select **Status** or run `rb-sync status`. A pending journal makes this a recovery operation. Sync, launch and automatic publication also check it first. Opening a DJ app directly bypasses this protection.
3. On a recovered transfer the app stops and the CLI returns 6. Run Status again, review the base, HEAD and local folders, then retry the intended action separately. Recovery never starts a DJ app.
4. If verification fails, preserve every active folder, adjacent RB-Backup folder and the complete local state directory, including pending.json. Check the mount and permissions. Never delete the journal to force a sync. If the contents changed, make independent copies before manual reconciliation.

Before swapping folders the client writes and synchronizes a private local journal containing the repository ID, ordered paths, transaction ID and old and new manifests. The transaction ID and root index identify adjacent backups. A receipt in state.json distinguishes a committed installation from an interrupted one. Recovery verifies all pairs against the manifests before reversing uncommitted swaps in reverse order. Changed pairs block recovery. Committed installations keep the new files. After rollback, the staged copies may remain beside the restored originals.

During publication the journal records the proposed snapshot. Recovery follows ancestry from HEAD and verifies the published tree before repairing local state. A COMPLETE marker alone cannot authorize restore. The client can release a lock with its own matching token. A crash during lock creation or removal can leave an empty lock. Do not remove an unknown lock based on age. Stop writers on every Mac, confirm the repository and HEAD, and inspect the lock before manually clearing an abandoned lock.

Before transfer, the client groups space estimates by filesystem device, allowing for complete staged files, per-entry overhead, serialized metadata and a 16 MiB reserve per device. The old folders already occupy space and swaps retain them. Shared APFS pools, extended attributes, other writers and NAS quotas can invalidate estimates. A failed transfer can leave unpublished staging data. Never promote it manually. A hard power failure or filesystem that loses acknowledged writes may require independent backups.
