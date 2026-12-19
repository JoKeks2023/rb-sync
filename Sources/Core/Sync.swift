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

public struct Sync {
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
            let id = UUID(), dir = folder(id)
            let stage = state.child(id.uuidString)
            try check()
            try stage.make()
            defer { try? fm.removeItem(at: stage) }
            try dir.make()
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
            }
            let metadata = dir.child("manifest.json")
            try metadata.save(Snapshot(id: id, parent: current, created: Date(), media: names, traktor: versions, files: files))
            let saved: Snapshot = try metadata.read()
            guard saved.files == files, try combined(roots.map { stored(dir, $0) }) == files else { throw Failure("Upload verification failed") }
            try check()
            guard try combined(roots) == files else { throw Failure("Library changed during upload") }
            let mutex = repo.child("publish.lock")
            try mutex.make()
            defer { try? fm.removeItem(at: mutex) }
            try check()
            guard try head.read() as UUID? == current, try config.read() as UUID == repository else { throw conflict }
            try dir.child("COMPLETE").save(id)
            try head.save(id)
            device.base = id
            device.files = files
            try file.save(device)
            report("Published " + id.uuidString)
            return
        }
        if !restore && !behind { report(changed ? "Local changes pending" : "Up to date"); return }
        guard let id = restore ? UUID(uuidString: args[1]) : current else { throw Failure("No valid snapshot selected") }
        let snapshot = try manifest(id)
        if !restore && changed && original != snapshot.files && !(device.base == nil && original?.keys.allSatisfy { roots.map(key).contains($0) } == true) { throw conflict }
        guard (snapshot.media ?? []) == names, (snapshot.traktor ?? []) == versions else { throw Failure("Snapshot folder configuration differs. Restore to a separate matching setup.") }
        let stages = roots.map { $0.deletingLastPathComponent().child("RB-Backup-" + UUID().uuidString) }
        let sources = roots.map { stored(folder(id), $0) }
        guard try combined(sources) == snapshot.files else { throw Failure("Corrupt snapshot") }
        for i in roots.indices {
            try check()
            report("Downloading " + roots[i].lastPathComponent)
            try fm.copyItem(at: sources[i], to: stages[i])
        }
        guard try combined(stages) == snapshot.files else { throw Failure("Download verification failed") }
        guard try combined(roots) == original, try head.read() as UUID? == current else { throw conflict }
        var installed: [Int] = []
        do {
            for i in roots.indices {
                let exists = original?[key(roots[i])] != nil
                try check()
                guard renamex_np(stages[i].path, roots[i].path, UInt32(exists ? RENAME_SWAP : RENAME_EXCL)) == 0 else {
                    throw Failure("Atomic replacement failed")
                }
                installed.append(i)
                if exists { report("Backup: " + stages[i].path) }
            }
        } catch {
            for i in installed.reversed() {
                try check()
                let swap = original?[key(roots[i])] != nil
                guard renamex_np(roots[i].path, stages[i].path, UInt32(swap ? RENAME_SWAP : RENAME_EXCL)) == 0 else {
                    throw Failure("Partial replacement. Inspect RB-Backup folders before opening rekordbox.")
                }
            }
            throw error
        }
        device.base = current
        device.files = try current.map { try manifest($0).files }
        try file.save(device)
        report("Installed " + id.uuidString)
    }
}
