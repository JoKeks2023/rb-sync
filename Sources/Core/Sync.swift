import Foundation
import CryptoKit
import AppKit

public let fm = FileManager.default
public struct Failure: Error {
    public let message: String
    public let code: Int32
    init(_ message: String, _ code: Int32 = 1) {
        self.message = message
        self.code = code
    }
}
extension URL {
    public func child(_ name: String) -> URL { appendingPathComponent(name) }
    func make() throws { try fm.createDirectory(at: self, withIntermediateDirectories: false) }
    func save<T: Encodable>(_ value: T) throws {
        try JSONEncoder().encode(value).write(to: self, options: .atomic)
    }
    func read<T: Decodable>() throws -> T {
        try JSONDecoder().decode(T.self, from: Data(contentsOf: self))
    }
    func exists() throws -> Bool {
        var info = stat()
        if lstat(path, &info) == 0 {
            guard info.st_mode & S_IFMT != S_IFLNK else { throw Failure("Unsupported symbolic link") }
            return true
        }
        if errno == ENOENT { return false }
        throw Failure("Cannot inspect path. Check mount and permissions.")
    }
}

struct Entry: Codable, Equatable {
    let mode: Int
    let size: UInt64
    let hash: String?
}
typealias Tree = [String: Entry]
struct Snapshot: Codable {
    let id: UUID
    let parent: UUID?
    let created: Date
    let media: [String]?
    let traktor: [String]?
    let files: Tree
}
struct State: Codable {
    let repository: UUID
    let device: UUID
    var receipt: UUID? = nil
    var base: UUID?
    var files: Tree?
}
public func isDJProcess(_ name: String) -> Bool {
    let lower = name.lowercased()
    return lower.contains("rekordbox") || lower.contains("traktor")
}

public func idle() throws {
    let ps = Process(), pipe = Pipe()
    ps.executableURL = URL(fileURLWithPath: "/bin/ps")
    ps.arguments = ["-axo", "comm="]
    ps.standardOutput = pipe
    try ps.run()
    let names = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
    ps.waitUntilExit()
    let running = NSWorkspace.shared.runningApplications.contains {
        [$0.bundleIdentifier, $0.localizedName, $0.executableURL?.path].compactMap { $0 }
            .contains(where: isDJProcess)
    }
    guard ps.terminationStatus == 0, !names.isEmpty, !running,
          !isDJProcess(names) else {
        throw Failure("Cannot confirm rekordbox and Traktor are closed. Quit both and retry.", 3)
    }
}

public struct AutoPublish {
    public init(lastNight: Date? = nil) { self.lastNight = lastNight }
    public var due: Date?
    public var lastNight: Date?

    public mutating func closed(at now: Date) {
        due = now.addingTimeInterval(15)
    }

    public mutating func take(at now: Date, available: Bool, calendar: Calendar = .current) -> Bool {
        guard available else { return false }
        let hour = calendar.component(.hour, from: now)
        let nightly = (3..<6).contains(hour) && !(lastNight.map { calendar.isDate($0, inSameDayAs: now) } ?? false)
        guard due.map({ now >= $0 }) ?? nightly else { return false }
        due = nil
        if nightly { lastNight = now }
        return true
    }
}

private struct PendingTransfer: Codable {
    enum Kind: String, Codable { case publish, install }
    let kind: Kind
    let token: UUID
    let repository: UUID
    let snapshot: UUID
    let paths: [String]
    let before: Tree?
    let after: Tree

    func backup(_ root: URL, index: Int) -> URL {
        root.deletingLastPathComponent().child("RB-Backup-\(token.uuidString)-\(index)")
    }

    // The local state lock serializes retries. Remove only our own empty marker.
    func release(_ mutex: URL) throws {
        let marker = mutex.child(token.uuidString)
        if try marker.exists() {
            guard rmdir(marker.path) == 0, rmdir(mutex.path) == 0 else {
                throw Failure("Cannot release publish.lock. Check the original share before retrying.")
            }
        }
    }
}

private func requireSpace(_ copies: [(URL, UInt64)], capacity: (URL) throws -> UInt64) throws {
    var totals: [dev_t: UInt64] = [:]
    for (folder, bytes) in copies {
        var info = stat()
        guard stat(folder.path, &info) == 0 else { throw Failure("Storage unavailable. Check mounted volumes.") }
        let (required, overflow) = (totals[info.st_dev] ?? 16 * 1024 * 1024).addingReportingOverflow(bytes)
        let free = try capacity(folder)
        guard !overflow, required <= free else {
            func amount(_ bytes: UInt64) -> String {
                ByteCountFormatter.string(fromByteCount: Int64(clamping: bytes), countStyle: .file)
            }
            throw Failure("Insufficient space at \(folder.lastPathComponent). Need \(amount(required)) including staging and reserve, \(amount(free)) available. Free space and retry.", 5)
        }
        totals[info.st_dev] = required
    }
}

private func storageCost(_ files: Tree) throws -> UInt64 {
    var total: UInt64 = 0
    for entry in files.values {
        let (next, overflow) = total.addingReportingOverflow(entry.size)
        guard !overflow, next <= UInt64.max - 4096 else { throw Failure("Invalid snapshot size") }
        total = next + 4096
    }
    return total
}

private func flushFile(_ url: URL) throws {
    let handle = try FileHandle(forWritingTo: url)
    defer { try? handle.close() }
    try handle.synchronize()
}

public struct Sync {
    var capacity: (URL) throws -> UInt64 = { folder in
        let stats = try fm.attributesOfFileSystem(forPath: folder.path)
        guard let free = stats[.systemFreeSize] as? NSNumber else { throw Failure("Cannot check available storage") }
        return free.uint64Value
    }
    var translatesPermissions: (URL) throws -> Bool = { folder in
        try folder.resourceValues(forKeys: [.volumeIsLocalKey]).volumeIsLocal == false
    }
    var checkpoint: (String) throws -> Void = { _ in }

    let repo, local, state: URL
    var media: [URL] = []
    var traktor3: URL? = nil
    var traktor4: URL? = nil
    var report: (String) -> Void = { print($0) }
    public var check: () throws -> Void = idle

    public init(repo: URL, local: URL, state: URL, media: [URL] = [],
                traktor3: URL? = nil, traktor4: URL? = nil,
                report: @escaping (String) -> Void = { print($0) },
                check: @escaping () throws -> Void = idle) {
        self.repo = repo
        self.local = local
        self.state = state
        self.media = media
        self.traktor3 = traktor3
        self.traktor4 = traktor4
        self.report = report
        self.check = check
    }

    func scan(_ root: URL) throws -> Tree {
        var tree = Tree()
        func visit(_ url: URL, _ key: String) throws {
            let attrs = try fm.attributesOfItem(atPath: url.path)
            let mode = (attrs[.posixPermissions] as! NSNumber).intValue
            guard tree[key] == nil else { throw Failure("Ambiguous path") }
            switch attrs[.type] as? FileAttributeType {
            case .typeDirectory:
                tree[key] = Entry(mode: mode, size: 0, hash: nil)
                for name in try fm.contentsOfDirectory(atPath: url.path) {
                    try visit(url.child(name), key + "/" + name)
                }
            case .typeRegular:
                let handle = try FileHandle(forReadingFrom: url)
                defer { try? handle.close() }
                var hash = SHA256()
                var size: UInt64 = 0
                while let data = try handle.read(upToCount: 1048576), !data.isEmpty {
                    hash.update(data: data)
                    size += UInt64(data.count)
                }
                tree[key] = Entry(mode: mode, size: size, hash: Data(hash.finalize()).base64EncodedString())
            default: throw Failure("Unsupported file or link")
            }
        }
        try visit(root, "")
        return tree
    }

    public func execute(_ args: [String]) throws {
        do {
            try transfer(args)
        } catch {
            var cause: NSError? = error as NSError
            while let e = cause {
                if (e.domain == NSPOSIXErrorDomain && (e.code == ENOSPC || e.code == EDQUOT)) ||
                    (e.domain == NSCocoaErrorDomain && e.code == NSFileWriteOutOfSpaceError) {
                    throw Failure("Disk full or quota exceeded. Free space, keep DJ apps closed and use Status to check recovery.", 5)
                }
                cause = e.userInfo[NSUnderlyingErrorKey] as? NSError
            }
            if (try? state.child("pending.json").exists()) == true, !(error is Failure) {
                throw Failure("Transfer interrupted. Keep DJ apps closed, reconnect the share and run Status. " + error.localizedDescription, 6)
            }
            throw error
        }
    }

    private func transfer(_ args: [String]) throws {
        let names = media.map { $0.lastPathComponent }.sorted()
        guard Set(names.map { $0.lowercased() }).count == names.count else { throw Failure("Use unique media folder names") }
        let profiles = [traktor3, traktor4].compactMap { $0 }
        let roots = media + profiles + [local]
        func key(_ url: URL) -> String {
            if url == local { return "" }
            if url == traktor3 { return "traktor3" }
            if url == traktor4 { return "traktor4" }
            return "media/" + url.lastPathComponent
        }
        let versions = profiles.map(key)
        func stored(_ dir: URL, _ url: URL) -> URL { dir.child(url == local ? "library" : key(url)) }
        func combined(_ locations: [URL]) throws -> Tree? {
            var result = Tree()
            for (root, path) in zip(roots, locations) where try path.exists() {
                for (relative, entry) in try scan(path) { result[key(root) + relative] = entry }
            }
            return result.isEmpty ? nil : result
        }
        let paths = ([repo, state] + roots).map { $0.standardizedFileURL.resolvingSymlinksInPath().path.lowercased() + "/" }
        guard !paths.contains("//") else { throw Failure("Cannot sync filesystem root") }
        for path in paths where paths.filter({ $0.hasPrefix(path) }).count != 1 {
            throw Failure("Choose separate, non-overlapping directories")
        }
        guard try repo.exists() else { throw Failure("Repository unavailable. Local library may be stale.") }
        let network = try translatesPermissions(repo)
        // A share may synthesize every file mode. Only the transport tree can
        // differ in permissions. Staging and active trees still match exactly.
        func verifiedRemote(_ paths: [URL], _ expected: Tree) throws -> Bool {
            guard let actual = try combined(paths), actual.count == expected.count else { return false }
            if !network { return actual == expected }
            return actual.allSatisfy { name, entry in
                guard let original = expected[name] else { return false }
                return entry.hash == original.hash && entry.size == original.size
                    && (0...0o777).contains(original.mode)
            }
        }
        func restoreModes(_ path: URL, _ prefix: String, _ expected: Tree) throws {
            // Walk the actual local copy, never construct paths from the manifest.
            let attributes = try fm.attributesOfItem(atPath: path.path)
            let type = attributes[.type] as? FileAttributeType
            guard let entry = expected[prefix], (0...0o777).contains(entry.mode),
                  type == (entry.hash == nil ? .typeDirectory : .typeRegular) else {
                throw Failure("Invalid staged entry or unsupported permissions")
            }
            if type == .typeDirectory {
                for name in try fm.contentsOfDirectory(atPath: path.path) {
                    try restoreModes(path.child(name), prefix + "/" + name, expected)
                }
            }
            try fm.setAttributes([.posixPermissions: entry.mode], ofItemAtPath: path.path)
        }
        let config = repo.child("repository.json"), head = repo.child("HEAD.json")
        let snapshots = repo.child("snapshots")
        if args == ["init"] {
            guard try fm.contentsOfDirectory(atPath: repo.path).isEmpty else { throw Failure("Select an empty repository directory") }
            try snapshots.make()
            try head.save(nil as UUID?)
            try config.save(UUID())
            report("Repository initialized")
            return
        }
        let repository: UUID = try config.read()
        let current: UUID? = try head.read()
        func folder(_ id: UUID) -> URL { snapshots.child(id.uuidString) }
        func manifest(_ id: UUID) throws -> Snapshot {
            let dir = folder(id)
            let marker: UUID = try dir.child("COMPLETE").read()
            let snapshot: Snapshot = try dir.child("manifest.json").read()
            guard marker == id, snapshot.id == id else { throw Failure("Invalid snapshot") }
            return snapshot
        }
        if args == ["history"] {
            var next = current, seen = Set<UUID>()
            while let id = next {
                guard seen.insert(id).inserted else { throw Failure("Invalid ancestry") }
                let s = try manifest(id)
                report(id.uuidString + "  " + s.created.formatted())
                next = s.parent
            }
            return
        }
        try fm.createDirectory(at: state, withIntermediateDirectories: true)
        let lock = open(state.child("lock").path, O_CREAT | O_RDWR, 0o600)
        guard lock >= 0 else { throw Failure("Cannot open local lock") }
        defer { close(lock) }
        guard flock(lock, LOCK_EX | LOCK_NB) == 0 else { throw Failure("Another sync is active") }
        let file = state.child("state.json")
        var device: State = try file.exists() ? file.read() : State(repository: repository, device: UUID())
        guard device.repository == repository else { throw Failure("Different repository") }
        let journal = state.child("pending.json")
        let mutex = repo.child("publish.lock")
        let pathsInOrder = roots.map { $0.standardizedFileURL.path }
        func part(_ tree: Tree?, _ root: URL) -> Tree? {
            let prefix = key(root)
            guard let tree = tree, tree[prefix] != nil else { return nil }
            var result: Tree = [:]
            for (path, entry) in tree where path == prefix || path.hasPrefix(prefix + "/") {
                result[String(path.dropFirst(prefix.count))] = entry
            }
            return result
        }
        func writeJournal(_ transfer: PendingTransfer) throws {
            try journal.save(transfer)
            try flushFile(journal)
        }
        func commit(_ transfer: PendingTransfer) throws {
            device.receipt = transfer.token
            try file.save(device)
            try flushFile(file)
        }
        func rollback(_ transfer: PendingTransfer) throws {
            // Derive progress from both trees, including a crash immediately after rename.
            var swaps: [(URL, URL, Bool)] = []
            for (i, root) in roots.enumerated() {
                let backup = transfer.backup(root, index: i)
                let old = part(transfer.before, root)
                let new = part(transfer.after, root)
                guard new != nil else { throw Failure("Incomplete recovery manifest") }
                let active = try root.exists() ? scan(root) : nil
                let spare = try backup.exists() ? scan(backup) : nil
                if active == old && spare == new { continue }
                guard active == new && spare == old else {
                    throw Failure("Recovery stopped. A folder changed or is missing. Preserve all RB-Backup folders and verify the original volumes.", 6)
                }
                swaps.append((root, backup, old != nil))
            }
            for (root, backup, existed) in swaps.reversed() {
                try check()
                guard renamex_np(root.path, backup.path, UInt32(existed ? RENAME_SWAP : RENAME_EXCL)) == 0 else {
                    throw Failure("Rollback interrupted. Close DJ apps and retry with the same folders.", 6)
                }
            }
            guard try combined(roots) == transfer.before else { throw Failure("Rollback verification failed", 6) }
        }
        if try journal.exists() {
            try check()
            let pending: PendingTransfer = try journal.read()
            guard pending.repository == repository, pending.paths == pathsInOrder else {
                throw Failure("Recovery pending. Reconnect the original repository and folders in the same order.", 6)
            }
            switch pending.kind {
            case .install:
                if device.receipt == pending.token {
                    guard try combined(roots) == pending.after else { throw Failure("Installed files changed. Check backups before recovery.", 6) }
                } else {
                    try rollback(pending)
                }
            case .publish:
                // HEAD can have advanced again while this device was offline.
                var next = current, seen = Set<UUID>()
                while let id = next {
                    guard seen.insert(id).inserted else { throw Failure("Invalid history") }
                    let snapshot = try manifest(id)
                    if id == pending.snapshot {
                        guard snapshot.files == pending.after,
                              try verifiedRemote(roots.map { stored(folder(id), $0) }, pending.after) else {
                            throw Failure("Published snapshot failed recovery verification.", 6)
                        }
                        device.base = id
                        device.files = pending.after
                        try commit(pending)
                        break
                    }
                    if id == device.base { break }
                    next = snapshot.parent
                }
                try pending.release(mutex)
            }
            try fm.removeItem(at: journal)
            throw Failure("Recovered an interrupted transfer. No further action ran. Review Status and backups, then retry.", 6)
        }
        report("Base " + (device.base?.uuidString ?? "none") + " · HEAD " + (current?.uuidString ?? "empty"))
        if args == ["status"] { return }
        try check()
        let published = try current.map(manifest)
        if args == ["launch"] && current == nil { throw Failure("Publish the first snapshot before launching.") }
        if args == ["automatic"] && device.base == nil { throw Failure("Sync manually before enabling automatic publication.") }
        let previous = published?.traktor ?? []
        let adding = Set(previous).isSubset(of: versions)
        if current != nil && previous != versions && !(args == ["push"] && adding) {
            throw Failure("Match the published Traktor profiles (\(previous.joined(separator: ", "))). To add profiles, use Publish on the current Mac.")
        }
        if (published?.media ?? names) != names {
            throw Failure("Media folder names must match the published setup. Use a new repository and state to change the set.")
        }
        let original = try combined(roots)
        // An empty destination for a newly added profile has no edits.
        var baseline = original
        if let prior = device.files {
            for version in versions where prior[version] == nil && original?[version]?.hash == nil {
                baseline?.removeValue(forKey: version)
            }
        }
        let changed = baseline != device.files
        let behind = device.base != current
        let restore = args.first == "restore"
        let conflict = Failure("Conflict. Back up local changes and use restore <id> to explicitly select a snapshot.", 4)
        if args == ["automatic"] && !changed { report("No local changes"); return }
        if args == ["launch"] && !behind {
            guard roots.allSatisfy({ original?[key($0)] != nil }) else { throw Failure("Missing local folder. Check the setup before launching.") }
            guard try head.read() as UUID? == current else { throw conflict }
        }
        if args == ["automatic"] || args == ["push"] || (args == ["sync"] && !behind) {
            guard !behind else { throw conflict }
            guard let files = original, roots.allSatisfy({ files[key($0)] != nil }), files.contains(where: { $0.key.hasPrefix("/") && $0.value.hash != nil }) else { throw Failure("Missing or empty library") }
            for version in versions {
                guard files[version + "/collection.nml"]?.hash != nil else {
                    throw Failure("Select the \(version) Root Directory containing collection.nml.")
                }
            }
            if !changed { report("Up to date"); return }
            if let id = current { _ = try manifest(id) }
            let cost = try storageCost(files)
            let metadataBytes = UInt64(try JSONEncoder().encode(files).count)
            try requireSpace([(state, cost), (state, metadataBytes * 3), (snapshots, cost),
                              (snapshots, metadataBytes)], capacity: capacity)
            let id = UUID(), dir = folder(id)
            let stage = state.child(id.uuidString)
            try check()
            try stage.make()
            defer { try? fm.removeItem(at: stage) }
            try dir.make()
            // Never remove a remote tree once publication could have started.
            var publishing = false
            defer {
                if !publishing, (try? config.read() as UUID) == repository,
                   (try? dir.child("COMPLETE").exists()) == false {
                    try? fm.removeItem(at: dir)
                }
            }
            if !media.isEmpty {
                try stage.child("media").make()
                try dir.child("media").make()
            }
            for root in roots {
                try check()
                report("Staging " + root.lastPathComponent)
                try fm.copyItem(at: root, to: stored(stage, root))
            }
            guard try combined(roots.map { stored(stage, $0) }) == files else { throw Failure("Local copy changed") }
            for root in roots {
                try check()
                report("Uploading " + root.lastPathComponent)
                try fm.copyItem(at: stored(stage, root), to: stored(dir, root))
                try checkpoint("uploaded")
            }
            let metadata = dir.child("manifest.json")
            try metadata.save(Snapshot(id: id, parent: current, created: Date(), media: names, traktor: versions, files: files))
            let saved: Snapshot = try metadata.read()
            guard saved.id == id, saved.parent == current, saved.media == names, saved.traktor == versions, saved.files == files, try verifiedRemote(roots.map { stored(dir, $0) }, files) else { throw Failure("Upload verification failed") }
            try check()
            guard try combined(roots) == files else { throw Failure("Library changed during upload") }
            let pending = PendingTransfer(kind: .publish, token: UUID(), repository: repository,
                                          snapshot: id, paths: pathsInOrder, before: nil, after: files)
            try check()
            try writeJournal(pending)
            do {
                try mutex.make()
            } catch {
                try fm.removeItem(at: journal)
                if try mutex.exists() { throw Failure("Publication locked. Check other writers before retrying.") }
                throw error
            }
            do {
                try mutex.child(pending.token.uuidString).make()
                try check()
                guard try head.read() as UUID? == current, try config.read() as UUID == repository else { throw conflict }
                try checkpoint("beforeComplete")
                publishing = true
                try dir.child("COMPLETE").save(id)
                try checkpoint("beforeHead")
                try check()
                guard try config.read() as UUID == repository, try mutex.child(pending.token.uuidString).exists(),
                      try head.read() as UUID? == current, try manifest(id).files == files else {
                    throw Failure("Publication interrupted. Check the original share and run Status.", 6)
                }
                try head.save(id)
                try checkpoint("afterHead")
                guard try head.read() as UUID? == id, try config.read() as UUID == repository else {
                    throw Failure("Unconfirmed publication. Reconnect and check Status.", 6)
                }
                device.base = id
                device.files = files
                try commit(pending)
                try pending.release(mutex)
                try fm.removeItem(at: journal)
            } catch {
                try? pending.release(mutex)
                throw error
            }
            report("Published " + id.uuidString)
            return
        }
        if !restore && !behind { report(changed ? "Local changes pending" : "Up to date"); return }
        guard let id = restore ? UUID(uuidString: args[1]) : current else { throw Failure("No valid snapshot selected") }
        if restore {
            // A COMPLETE marker alone does not prove HEAD ever referenced a snapshot.
            var cursor = current, seen = Set<UUID>()
            while let next = cursor, next != id {
                guard seen.insert(next).inserted else { throw Failure("Invalid history") }
                cursor = try manifest(next).parent
            }
            guard cursor == id else { throw Failure("Snapshot is outside published history") }
        }
        let snapshot = try manifest(id)
        if !restore && changed && original != snapshot.files && !(device.base == nil && original?.keys.allSatisfy { roots.map(key).contains($0) } == true) { throw conflict }
        guard (snapshot.media ?? []) == names, (snapshot.traktor ?? []) == versions else { throw Failure("Snapshot folder configuration differs. Restore to a separate matching setup.") }
        let pending = PendingTransfer(kind: .install, token: UUID(), repository: repository,
                                      snapshot: id, paths: pathsInOrder, before: original, after: snapshot.files)
        let stages = roots.indices.map { pending.backup(roots[$0], index: $0) }
        var storage = [(state, UInt64(try JSONEncoder().encode(pending).count) +
                               UInt64(try JSONEncoder().encode(published?.files).count))]
        for root in roots {
            guard let entries = part(snapshot.files, root) else { throw Failure("Missing snapshot root") }
            storage.append((root.deletingLastPathComponent(), try storageCost(entries)))
        }
        try requireSpace(storage, capacity: capacity)
        var journalStarted = false
        defer {
            if !journalStarted && (try? journal.exists()) == false {
                for stage in stages { try? fm.removeItem(at: stage) }
            }
        }
        let sources = roots.map { stored(folder(id), $0) }
        guard try verifiedRemote(sources, snapshot.files) else { throw Failure("Corrupt snapshot") }
        for i in roots.indices {
            try check()
            report("Downloading " + roots[i].lastPathComponent)
            try fm.copyItem(at: sources[i], to: stages[i])
            if network { try restoreModes(stages[i], key(roots[i]), snapshot.files) }
            try checkpoint("downloaded")
        }
        guard try combined(stages) == snapshot.files else { throw Failure("Download verification failed") }
        guard try combined(roots) == original, try head.read() as UUID? == current,
              try config.read() as UUID == repository else { throw conflict }
        try check()
        try writeJournal(pending)
        journalStarted = true
        for i in roots.indices {
            let exists = original?[key(roots[i])] != nil
            try check()
            guard renamex_np(stages[i].path, roots[i].path, UInt32(exists ? RENAME_SWAP : RENAME_EXCL)) == 0 else {
                let code = errno
                try rollback(pending)
                try fm.removeItem(at: journal)
                throw NSError(domain: NSPOSIXErrorDomain, code: Int(code))
            }
            try checkpoint("swapped")
            if exists { report("Backup: " + stages[i].path) }
        }
        try check()
        guard try combined(roots) == snapshot.files else { throw Failure("Installation verification failed", 6) }
        device.base = current
        device.files = published?.files
        try checkpoint("beforeState")
        try commit(pending)
        try checkpoint("afterState")
        try fm.removeItem(at: journal)
        report("Installed " + id.uuidString)
    }
}
