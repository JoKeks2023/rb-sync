import Foundation
import CryptoKit

public protocol StorageProvider {
    func execute(_ engine: Sync, _ arguments: [String]) throws
}

public struct FolderStorage: StorageProvider {
    public init() {}
    public func execute(_ engine: Sync, _ arguments: [String]) throws {
        try engine.execute(arguments)
    }
}

// Providers with non-filesystem payloads participate in the engine's
// journal boundary. No local baseline advances before publish succeeds.
protocol SnapshotTransport: AnyObject {
    func fetch(_ snapshot: Snapshot, path: String) throws -> URL
    func prepare(_ snapshot: Snapshot, directory: URL) throws
    func publish(_ snapshot: Snapshot) throws
    func checkTip() throws
}

// Keys are opaque provider IDs. A create must never replace a previous object.
protocol ObjectStore {
    func allocate() throws -> String
    func slotKey() throws -> String
    func refresh() throws
    func validateCachedSlot(_ key: String, data: Data) throws
    func read(_ key: String) throws -> Data?
    func create(_ key: String, data: Data) throws
}

extension ObjectStore {
    func slotKey() throws -> String { try allocate() }
    func refresh() throws {}
    func validateCachedSlot(_ key: String, data: Data) throws {}
}

func validKey(_ key: String) -> Bool {
    !key.isEmpty && key.utf8.count <= 200 && key.utf8.allSatisfy {
        (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || $0 == 45 || $0 == 95
    }
}

private struct Block: Codable {
    let key: String
    let digest: Data
}

private struct Version: Codable {
    let snapshot: Snapshot
    let objects: [String: [Block]]
}

// The root has no version. Each immutable slot reserves the next unique ID.
// Two writers based on the same slot must create the very same successor.
private struct Slot: Codable {
    let repository: UUID
    let next: String
    let version: [Block]?
}

public final class CloudStorage: StorageProvider, SnapshotTransport {
    private let store: ObjectStore
    private let root: String
    private var tip = ""
    private var repository = UUID()
    private var meter: TransferMeter?
    private var staged: Data?
    private var stagedID: UUID?
    private var objects = [String: [Block]]()
    private var scratch: URL!
    private var state: URL!
    private var resume: URL { state.child("verified-uploads") }

    private func cacheName(_ key: String) -> String {
        SHA256.hash(data: Data(key.utf8)).map { String(format: "%02x", $0) }.joined()
    }
    private let blockSize = 5 * 1024 * 1024

    init(store: ObjectStore, root: String) {
        self.store = store
        self.root = root
    }

    static func validRoot(_ store: ObjectStore, _ key: String) throws -> Bool {
        guard validKey(key), let data = try store.read(key) else { return false }
        let slot = try JSONDecoder().decode(Slot.self, from: data)
        return slot.version == nil && validKey(slot.next)
    }

    static func initialize(_ store: ObjectStore, root: String? = nil) throws -> String {
        let key = try root ?? store.slotKey()
        let slot = Slot(repository: UUID(), next: try store.slotKey(), version: nil)
        let data = try JSONEncoder().encode(slot)
        try store.create(key, data: data)
        guard try store.read(key) == data else { throw Failure("Cannot confirm repository creation.") }
        return key
    }

    private func upload(_ data: Data, resumable: Bool = false) throws -> Block {
        let digest = Data(SHA256.hash(data: data))
        let file = resume.child(cacheName(digest.base64EncodedString()))
        if resumable, let block: Block = try? file.read(), block.digest == digest, validKey(block.key),
           try store.read(block.key) == data { return block }
        let key = try store.allocate()
        try store.create(key, data: data)
        guard try store.read(key) == data else { throw Failure("Cloud upload verification failed.") }
        let block = Block(key: key, digest: digest)
        if resumable { try file.save(block) }
        return block
    }

    private func download(_ block: Block) throws -> Data {
        guard validKey(block.key), let data = try store.read(block.key),
              Data(SHA256.hash(data: data)) == block.digest else {
            throw Failure("Cloud object missing or corrupt. Keep your local copies.")
        }
        return data
    }

    func fetch(_ snapshot: Snapshot, path: String) throws -> URL {
        guard let entry = snapshot.files[path], let hash = entry.hash, let blocks = objects[hash] else {
            throw Failure("Incomplete cloud inventory.")
        }
        // Only one temporary payload exists at a time. Sync copies it into
        // staging immediately and checks the full tree before installation.
        let temp = scratch.child("payload")
        try Data().write(to: temp, options: .atomic)
        let file = try FileHandle(forWritingTo: temp)
        defer { try? file.close() }
        var digest = SHA256()
        var size: UInt64 = 0
        for block in blocks {
            try autoreleasepool {
                let bytes = try download(block)
                size += UInt64(bytes.count)
                guard size <= entry.size else { throw Failure("Cloud object exceeds manifest size.") }
                digest.update(data: bytes)
                try file.write(contentsOf: bytes)
            }
        }
        guard size == entry.size, Data(digest.finalize()).base64EncodedString() == hash else {
            throw Failure("Cloud file checksum mismatch.")
        }
        return temp
    }

    func prepare(_ snapshot: Snapshot, directory: URL) throws {
        var unique = Tree()
        for entry in snapshot.files.values {
            if let hash = entry.hash, objects[hash] == nil { unique[hash] = entry }
        }
        meter?.begin("Uploading and verifying cloud blocks", tree: unique)
        var additions = [String: [Block]]()
        for (path, entry) in snapshot.files {
            guard let hash = entry.hash, objects[hash] == nil, additions[hash] == nil else { continue }
            let file = try FileHandle(forReadingFrom: payloadPath(path, in: directory))
            defer { try? file.close() }
            var blocks = [Block]()
            var digest = SHA256()
            while true {
                let more = try autoreleasepool { () throws -> Bool in
                    guard let bytes = try file.read(upToCount: blockSize), !bytes.isEmpty else { return false }
                    digest.update(data: bytes)
                    blocks.append(try upload(bytes, resumable: true))
                    meter?.add(UInt64(bytes.count))
                    return true
                }
                if !more { break }
            }
            guard Data(digest.finalize()).base64EncodedString() == hash else { throw Failure("Staged content changed.") }
            additions[hash] = blocks
            meter?.file()
        }
        meter?.begin("Committing cloud version")
        let data = try JSONEncoder().encode(Version(snapshot: snapshot, objects: additions))
        var blocks = [Block]()
        for start in stride(from: 0, to: data.count, by: blockSize) {
            blocks.append(try upload(data.subdata(in: start..<min(start + blockSize, data.count))))
        }
        stagedID = snapshot.id
        staged = try JSONEncoder().encode(Slot(repository: repository, next: try store.slotKey(), version: blocks))
    }

    func checkTip() throws {
        try store.refresh()
        guard try store.read(tip) == nil else { throw Failure("Cloud changed on another Mac. Sync again.", 4) }
    }

    func publish(_ snapshot: Snapshot) throws {
        guard stagedID == snapshot.id, let data = staged else { throw Failure("Missing staged version.") }
        try checkTip()
        try store.create(tip, data: data)
        guard try store.read(tip) == data else { throw Failure("Publication unconfirmed. Check Status.", 6) }
        try data.write(to: state.child("inventory").child(cacheName(tip) + ".json"), options: .atomic)
        try state.child("last-slot.json").save(tip)
    }

    public func execute(_ engine: Sync, _ arguments: [String]) throws {
        meter = engine.progress.map { TransferMeter(sink: $0) }
        defer { meter = nil }
        meter?.begin("Checking cloud history")
        guard validKey(root), arguments != ["init"] else { throw Failure("Use Cloud Setup to create a repository.") }
        let statePrefix = engine.state.standardizedFileURL.resolvingSymlinksInPath().path.lowercased() + "/"
        let roots = engine.media + [engine.local] + [engine.traktor3, engine.traktor4].compactMap { $0 }
        for root in roots {
            let path = root.standardizedFileURL.resolvingSymlinksInPath().path.lowercased() + "/"
            guard path != "//", !path.hasPrefix(statePrefix), !statePrefix.hasPrefix(path) else {
                throw Failure("Keep libraries outside cloud state.")
            }
        }
        try fm.createDirectory(at: engine.state, withIntermediateDirectories: true)
        let lock = open(engine.state.child("cloud.lock").path, O_CREAT | O_RDWR | O_NOFOLLOW, 0o600)
        guard lock >= 0 else { throw Failure("Cloud state unavailable.") }
        defer { close(lock) }
        guard flock(lock, LOCK_EX | LOCK_NB) == 0 else { throw Failure("Cloud sync in progress.") }
        state = engine.state
        try fm.createDirectory(at: resume, withIntermediateDirectories: true)
        scratch = engine.state.deletingLastPathComponent().child("Transfer-" + UUID().uuidString)
        try scratch.make()
        defer { try? fm.removeItem(at: scratch) }
        let snapshots = scratch.child("snapshots")
        try fm.createDirectory(at: snapshots, withIntermediateDirectories: true)
        let cache = engine.state.child("inventory")
        try fm.createDirectory(at: cache, withIntermediateDirectories: true)
        try store.refresh()
        guard let data = try store.read(root) else { throw Failure("Cloud repository unavailable. Check account and code.") }
        let seed = try JSONDecoder().decode(Slot.self, from: data)
        guard seed.version == nil else { throw Failure("Invalid pairing code.") }
        repository = seed.repository
        tip = seed.next
        staged = nil
        objects.removeAll()
        let pin = state.child("repository.json")
        if try pin.exists() {
            guard try pin.read() as UUID == repository else { throw Failure("Cloud repository identity changed.") }
        } else { try pin.save(repository) }
        var parent: UUID?
        var visited = Set<String>()
        var ids = Set<UUID>()
        let full = arguments == ["verify"]
        let anchor = engine.state.child("last-slot.json")
        let prior: String? = try anchor.exists() ? anchor.read() : nil
        var last: String?
        while true {
            guard validKey(tip), visited.insert(tip).inserted else { throw Failure("Invalid cloud history.") }
            let record = cache.child(cacheName(tip) + ".json")
            let cached = try record.exists() ? Data(contentsOf: record) : nil
            let bytes: Data?
            if full || prior == tip || cached == nil {
                bytes = try store.read(tip)
                if let cached = cached, bytes != cached { throw Failure("Cloud history changed or missing.") }
            } else if let cached = cached {
                try store.validateCachedSlot(tip, data: cached)
                bytes = cached
            } else { throw Failure("Missing slot cache.") }
            guard let bytes = bytes else { break }
            let slot = try JSONDecoder().decode(Slot.self, from: bytes)
            guard slot.repository == repository, let blocks = slot.version else { throw Failure("Invalid cloud version.") }
            var metadata = Data()
            for block in blocks {
                guard validKey(block.key) else { throw Failure("Invalid object ID.") }
                let file = cache.child(cacheName(block.key) + ".block")
                if !full, let local = try? Data(contentsOf: file), Data(SHA256.hash(data: local)) == block.digest {
                    metadata.append(local)
                } else {
                    let part = try download(block)
                    try part.write(to: file, options: .atomic)
                    metadata.append(part)
                }
            }
            let version = try JSONDecoder().decode(Version.self, from: metadata)
            let snapshot = version.snapshot
            guard snapshot.parent == parent, ids.insert(snapshot.id).inserted,
                  snapshot.digest == fingerprint(snapshot.files),
                  version.objects.keys.allSatisfy({ objects[$0] == nil }) else { throw Failure("Broken cloud ancestry.") }
            objects.merge(version.objects) { old, _ in old }
            guard snapshot.files.values.allSatisfy({ $0.hash.map { objects[$0] != nil } ?? true }) else {
                throw Failure("Incomplete cloud version.")
            }
            let folder = snapshots.child(snapshot.id.uuidString)
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
            try folder.child("manifest.json").save(snapshot)
            try folder.child("COMPLETE").save(snapshot.id)
            if cached == nil { try bytes.write(to: record, options: .atomic) }
            last = tip
            parent = snapshot.id
            tip = slot.next
        }
        if let prior = prior, !visited.contains(prior) || prior == tip { throw Failure("Cloud history truncated.") }
        let local = state.child("state.json")
        if try local.exists() {
            let device: State = try local.read()
            if let base = device.base, !ids.contains(base) { throw Failure("Published history no longer includes this Mac's base.") }
        }
        if let last = last { try anchor.save(last) }
        try scratch.child("repository.json").save(repository)
        try scratch.child("HEAD.json").save(parent)
        var sync = engine
        sync.repo = scratch
        sync.cloud = self

        try sync.execute(arguments)
        if arguments == ["launch"] || arguments == ["verify"] { try checkTip() }
    }
}
