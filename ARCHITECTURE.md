# Snapshot protocol

Each device keeps a UUID, repository UUID, base and full baseline manifest in local state. A local advisory lock serializes operations sharing that state. Publication compares repeated scans of the original, staging and remote copies. Each UUID directory stays unpublished until COMPLETE and a HEAD update under an exclusive directory lock. Readers follow HEAD and parent links. Only cooperating clients on storage supporting exclusive mkdir and atomic file replacement are supported.

Downloads verify staged content against the manifest before an exclusive rename or atomic directory swap. FileManager copies metadata. SHA-256 covers regular file bytes. Paths, empty directories, sizes and POSIX modes are compared. Links and special files are rejected. ACLs, extended attributes and timestamps are not independently verified. Network shares can synthesize permissions. RB Sync verifies remote paths, types, sizes and file hashes against the manifest, then restores ordinary POSIX modes on the local staging tree and rechecks the full tree before installation. Special permission bits are rejected on network transfers. Restrict access to the share independently of the local permissions.

Process checks use running application metadata and process paths at operation boundaries. They cannot prevent a launch during a copy. Keep rekordbox closed throughout. The desktop launcher waits for a successful pull. Background publication uses the same base check and publication lock as manual push. No automatic pruning. All history is retained. After interruption inspect state, HEAD, backups and orphan staging folders. Only remove a stale publish.lock after confirming all writers have stopped. A crash between replacement and state update may require explicit restore. Never promote incomplete folders manually.

Use trusted storage only. Snapshots and manifests contain private data in plaintext. Hashes detect corruption, not malicious replacements.

## Incremental snapshots

The files table is the entire logical tree. New manifests carry a SHA-256 digest of normalized paths, modes, sizes and file hashes in sorted order. A missing origins field means the snapshot has the legacy full layout. Otherwise each unchanged regular file has a direct reference to the immutable snapshot ID and logical path holding its bytes. Paths without references use the current snapshot directory. No ancestor replay is required. Directory entries and changed permissions are reconstructed from the new manifest. Treat all older snapshots as live dependencies.

The writer indexes the preceding inventory by file hash. It stages, uploads and rereads the new payloads, checks source completion markers, then uses the existing locked publication protocol. File equality concerns the data fork, size and tracked permissions. Timestamps, ACLs and extended attributes are outside the checksum contract. A changed file transfers in full. New snapshots can reuse renamed content but do not search deleted history for duplicates.

A normal pull reuses SHA-256 matches locally, skips unchanged roots and verifies staged roots before installation. It still needs temporary local space for changed roots. Restore reads the selected version from the repository. Normal operations do not reread unchanged remote bytes. Use Verify to detect bit rot or missing referenced payloads. Verify scans the entire current version and does not audit unreferenced history.

Each device writes its latest local confirmation under devices using a random UUID. Status compares snapshot IDs and tree digests. Receipts are timestamped observations on a trusted share, not authentication or a distributed lock. A later local scan does not clear a failed NAS check for that version. A successful full verification does.

## Commit order and local copies

The client flushes the written volume before each commit point: before the local journal, after COMPLETE and after HEAD on folder repositories, before swapping folders and before the local commit. A failed flush stops the operation. Storage that acknowledges writes it has not saved can still lose them.

Unchanged files are cloned between local APFS folders and still checked by SHA-256. Space estimates leave them out. `.DS_Store` is ignored everywhere, including in older manifests.

Finalization uses an exclusive rename. exFAT rejects that call with ENOTSUP. In that case the client checks that the destination is absent and uses an ordinary rename while holding the publication lock. Other clients must respect that lock.

Preflight.swift walks all local roots before hashing and collects every problem in Failure.problems. For a publish to exFAT it preselects unusual or possibly colliding names per folder and creates empty files with them in .RB-Probe-UUID on the volume. Only names the volume rejects, merges or changes are reported. Names and paths are shown locally and never logged.

Before copying, Pull and Restore check that every destination can be swapped atomically. An unreadable HEAD.json or state.json stops with exit code 6 and is never overwritten.

## Music path check

TrackPaths.swift streams a rekordbox XML export or a Traktor collection and checks each location with stat. Memory use does not grow with the collection. A truncated, damaged or timed-out source never counts as a success, and neither does an entry count that differs from the declared one. An export older than the rekordbox database gives a partial result. Analysis files are used only as a hint because their local path format is undocumented. Reports keep up to 25 examples per category in memory. Diagnostics receive counts only.

## Multiple roots

Media entries use a media/folder namespace alongside the library in one manifest. The engine verifies all folders before installation, then swaps media first and the library last. A failed swap triggers reverse-order recovery if the process check still permits it. A crash or process launch can interrupt this sequence. Inspect each folder and adjacent backups before resuming.

## SSD copy recovery

From 0.2.2, External SSD mode saves a per-device `ssd-transfer.json` in the local SSD state directory before copying. The record binds the volume, repository, HEAD, base, ordered roots, command, transaction, snapshot and tree fingerprints. Publish writes into `.RB-Partial-<snapshot UUID>` at the repository root. Pull and confirmed import stage beside the destination roots in transaction-specific `RB-Backup-*` paths. Those paths can hold previous user data after installation. Never delete them as a generic cleanup step.

When the original disk returns or the app starts with it connected, the desktop app queues an interrupted copy independently of Sync on connect. It waits for the local DJ apps to close. A changed baseline, HEAD, path list or local tree blocks reuse. Existing blocks are read and compared with the source in 1 MiB chunks. Missing, truncated or damaged blocks are written again. Final checksum checks still run. A resume saves writes but can require substantial reads.

For installations, once the commit journal has been synced the copy record is removed. For SSD publication since 0.2.4, the record survives lock contention and is cleared after the local commit. During recovery, a published snapshot is verified before repairing local state. If HEAD and the baseline are unchanged, the matching unpublished snapshot can be moved back to partial staging using an exclusive rename. Review Status and resume separately after journal recovery.

Manual stop records the job token locally to suppress automatic restart. A paused process waits for Continue or Stop at a cooperative checkpoint. A sealed transaction cannot be interrupted by these controls. While copying, the engine checks the device number on entries, revalidates volume and repository identities periodically and at publication boundaries, and checks for a 16 MiB reserve on the write destination. These probes cannot prevent a cable pull between checks. Only unexpected exFAT companion entries with a matching manifest sibling and AppleDouble header are ignored during full remote verification. Downloads from exFAT use the manifest to select files. Explicitly tracked entries remain checksum-verified.

Status counts other partial upload directories without deciding whether they are abandoned. Up to 128 forgotten local download tokens are matched against adjacent staging paths for the configured folders. Regular backups are never classified by prefix alone. **Forget…** discards a copy request only and can leave partial files occupying space. Version 0.2.1 did not create these records and its failed copies cannot be resumed by updating.

## Recovery

1. Keep both DJ applications closed. Mount the original share and local volumes. Keep the same library paths, media folder order and RB Sync state directory.
2. Select **Status** or run `rb-sync status`. A pending journal makes this a recovery operation. Sync, launch and automatic publication also check it first. Opening a DJ app directly bypasses this protection.
3. On a recovered transfer the app stops and the CLI returns 6. Run Status again, review the base, HEAD and local folders, then retry the intended action separately. Recovery never starts a DJ app.
4. If verification fails, preserve every active folder, adjacent RB-Backup folder and the complete local state directory, including pending.json. Check the mount and permissions. Never delete the journal to force a sync. If the contents changed, make independent copies before manual reconciliation.

Before swapping folders the client writes and synchronizes a private local journal containing the repository ID, ordered paths, transaction ID and old and new manifests. The transaction ID and root index identify adjacent backups. A receipt in state.json distinguishes a committed installation from an interrupted one. Recovery verifies all pairs against the manifests before reversing uncommitted swaps in reverse order. Changed pairs block recovery. Committed installations keep the new files. After rollback, the staged copies may remain beside the restored originals.

During publication the journal records the proposed snapshot. Recovery follows ancestry from HEAD and verifies the published tree before repairing local state. A COMPLETE marker alone cannot authorize restore. The client can release a lock with its own matching token. A crash during lock creation or removal can leave an empty lock. Do not remove an unknown lock based on age. Stop writers on every Mac, confirm the repository and HEAD, and inspect the lock before manually clearing an abandoned lock.

Before transfer, the client groups estimates by filesystem device. From 0.2.3 the estimate rounds each non-empty payload up to the destination volume's minimum allocation unit. It queries Darwin [ATTR_VOL_MINALLOCATION](https://github.com/apple-oss-distributions/xnu/blob/main/bsd/man/man2/getattrlist.2) and falls back to the filesystem block size with a 4 KiB floor. It budgets one unit per directory, another 4 KiB per entry, serialized metadata and a 16 MiB reserve per device. The client calculates local staging and repository requirements separately. Direct SSD publication only needs local metadata. Resuming credits allocated blocks of files in the private staging tree. The estimate does not guarantee that the next write will succeed.

The repository may be exFAT, which can present synthesized permission bits. For such repositories the remote check compares paths, hashes and sizes. The client applies the recorded modes to the staged local tree and checks it before installation. Use APFS for local destinations.

Runtime space errors distinguish POSIX ENOSPC, EDQUOT and Cocoa out-of-space errors. The last active write phase, logical target and free space at recheck help diagnose failures. Cleanup can change free space before the recheck. The old folders already occupy space and swaps retain them. Shared APFS pools, extended attributes, other writers and NAS quotas can invalidate estimates. A failed transfer can leave unpublished staging data. Never promote it manually. A hard power failure or filesystem that loses acknowledged writes may require independent backups.

## Launch checksum cache

The local quick-v1.json file binds file stamps and a pre-scan FSEvents cursor to a repository, version and ordered set of roots. Keep state private because it contains local paths. Hashes come from the snapshot inventory checked against the local device baseline. The scanner still enumerates all entries and rejects unsupported types. It compares device, inode, birth time, size, permissions, modification and change times including nanoseconds. Event replay can invalidate additional hits. A dropped stream, timeout, unreadable cache or nonlocal source disables reuse.

Cache writes are best effort. Only a same-version launch can reuse hashes. Publication, installation, recovery and explicit verification always run without cache hits. Matching launches leave remote receipts unchanged. Local event history and metadata cannot prove storage integrity.

## Cloud providers (beta)

StorageProvider selects the folder engine or an object-backed adapter. The engine keeps its existing local lock, recovery journal, conflict checks, verified staging and atomic swaps. SnapshotTransport connects the journal boundary to cloud publication. A private temporary mirror holds manifests and staged data. State and the verified metadata cache are scoped to the provider and root ID.

The pairing code identifies an immutable seed with a repository UUID and a reserved successor key. Each version references a complete inventory and adds a map from new SHA-256 values to ordered blocks of up to 5 MiB. The writer reads back every uploaded block before publishing. Retrying a failed upload rechecks previously acknowledged blocks. Interrupted attempts can leave unreferenced objects. There is no automatic garbage collection.

Publication creates a small immutable record at the predecessor's reserved successor key. Google uses [pre-generated IDs](https://developers.google.com/workspace/drive/api/guides/manage-uploads) in appDataFolder. OneDrive uses [upload sessions](https://learn.microsoft.com/en-us/graph/api/driveitem-createuploadsession) with conflict behavior set to fail. A collision stops publication. The local baseline advances only after reading back the record. After an ambiguous completion, reconnect to the same repository and run Status to process recovery.

An ordinary operation walks the cached chain, rechecks its last known record and fetches new versions. Verify rereads the chain and all current file content. The cache reduces network calls but processing time grows with history. Missing or changed known records, invalid parent links and payload checksum failures block the operation. Checksums do not authenticate a malicious provider. The mirror can require additional local capacity and a hard crash can leave a temporary Transfer directory.

## rclone transport

RcloneStore separates media blocks under objects from small commit records under versions. Every record name combines the predecessor's reserved successor key with a SHA-256 digest of the record. Distinct writes for one successor therefore have distinct paths. The adapter lists versions, checks cached slot digests and rejects ambiguous successors. Each new block is copied with the immutable flag and read back for verification. No remote delete or directory synchronization command is used.

A remote listing is not a distributed lock. A writer may finish before a competing record is visible. The next complete listing detects the fork and blocks both branches. Keep publication manual and sequential. Background publication is also rejected by the provider. The local integration test uses a temporary configuration, working directory and synthetic libraries without reading existing rclone remotes.
