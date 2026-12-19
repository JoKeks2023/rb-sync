# Snapshot protocol

Each device keeps a UUID, repository UUID, base and full baseline manifest in local state. A local advisory lock serializes operations sharing that state. Publication compares repeated scans of the original, staging and remote copies. Each UUID directory stays unpublished until COMPLETE and a HEAD update under an exclusive directory lock. Readers follow HEAD and parent links. Only cooperating clients on storage supporting exclusive mkdir and atomic file replacement are supported.

Downloads verify source and staged trees before an exclusive rename or atomic directory swap. FileManager copies metadata. SHA-256 covers regular file bytes. Paths, empty directories, sizes and POSIX modes are compared. Links and special files are rejected. ACLs, extended attributes and timestamps are not independently verified. SMB permission translation can cause verification failures.

Process checks use running application metadata and process paths at operation boundaries. They cannot prevent a launch during a copy. Keep rekordbox closed throughout. The desktop launcher waits for a successful pull. Background publication uses the same base check and publication lock as manual push. No automatic pruning. All history is retained. After interruption inspect state, HEAD, backups and orphan staging folders. Only remove a stale publish.lock after confirming all writers have stopped. A crash between replacement and state update may require explicit restore. Never promote incomplete folders manually.

Use trusted storage only. Snapshots and manifests contain private data in plaintext. Hashes detect corruption, not malicious replacements.

## Multiple roots

Media entries use a media/folder namespace alongside the library in one manifest. The engine verifies all folders before installation, then swaps media first and the library last. A failed swap triggers reverse-order recovery if the process check still permits it. A crash or process launch can interrupt this sequence. Inspect each folder and adjacent backups before resuming.
