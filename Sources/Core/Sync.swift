import Foundation
import Darwin
import CryptoKit
import AppKit

public let fm = FileManager.default
public struct Failure: Error {
    public let message: String
    public let code: Int32
    // Every affected file, if a check before the transfer found any.
    public let problems: [FileProblem]
    init(_ message: String, _ code: Int32 = 1, problems: [FileProblem] = []) {
        self.message = message
        self.code = code
        self.problems = problems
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
struct Origin: Codable, Equatable {
    let snapshot: UUID
    let path: String
}

private struct Confirmation: Codable {
    let snapshot: UUID
    let digest: String
    let checked: Date
    let matches: Bool
    let audit: Bool?
    // Salted digests of media locations. Compared between Macs, never shown.
    var folders: [String: String]? = nil
}

// Use normalized paths and explicit field boundaries, independent of JSON key order.
func fingerprint(_ files: Tree) -> String {
    var hash = SHA256()
    for path in files.keys.sorted() {
        let entry = files[path]!
        let name = path.precomposedStringWithCanonicalMapping
        hash.update(data: Data("\(name.utf8.count):\(name):\(entry.mode):\(entry.size):\(entry.hash ?? "-")\n".utf8))
    }
    return Data(hash.finalize()).base64EncodedString()
}

private func checkedPath(_ name: String, below base: URL) throws -> URL {
    guard !name.contains("\0"), !name.isEmpty else { throw Failure("Invalid snapshot path") }
    var url = base
    for component in name.split(separator: "/", omittingEmptySubsequences: false) {
        guard !component.isEmpty, component != ".", component != ".." else { throw Failure("Invalid snapshot component") }
        url = url.child(String(component))
    }
    return url
}

func payloadPath(_ path: String, in directory: URL) throws -> URL {
    let name = path.hasPrefix("/") ? "library" + path : path
    guard ["library/", "media/", "traktor3/", "traktor4/"].contains(where: name.hasPrefix) else {
        throw Failure("Invalid file namespace")
    }
    return try checkedPath(name, below: directory)
}

private func fileIndex(_ tree: Tree) -> [String: String] {
    var result: [String: String] = [:]
    for (name, entry) in tree {
        if let hash = entry.hash { result[hash] = name }
    }
    return result
}

private func references(for files: Tree, parent: Snapshot?) -> [String: Origin] {
    guard let parent = parent else { return [:] }
    let index = fileIndex(parent.files)
    var result = [String: Origin]()
    for (path, entry) in files {
        guard let hash = entry.hash, let other = index[hash] else { continue }
        let source = parent.files[path]?.hash == hash ? path : other
        guard parent.files[source]?.size == entry.size else { continue }
        result[path] = parent.origins?[source] ?? Origin(snapshot: parent.id, path: source)
    }
    return result
}

struct Snapshot: Codable, Equatable {
    let id: UUID
    let parent: UUID?
    let created: Date
    let media: [String]?
    let traktor: [String]?
    var files: Tree
    var origins: [String: Origin]? = nil
    var digest: String? = nil

    var treeDigest: String { digest ?? fingerprint(files) }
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
    let active = Set(names.split(separator: "\n").map(String.init).filter(isDJProcess).map { ($0 as NSString).lastPathComponent })
    guard ps.terminationStatus == 0, !names.isEmpty, !running, active.isEmpty else {
        // rekordbox keeps a background agent that has to be quit separately.
        let list = active.isEmpty ? "" : " Still running: " + active.sorted().prefix(3).joined(separator: ", ") + "."
        throw Failure("Cannot confirm rekordbox and Traktor are closed. Quit both and retry." + list, 3)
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
    var before: Tree?
    var after: Tree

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

struct VolumeLayout {
    let unit: UInt64
    let exFAT: Bool

    static func read(_ folder: URL) throws -> VolumeLayout {
        var fs = statfs()
        guard statfs(folder.path, &fs) == 0 else { throw Failure("Cannot inspect storage. Check the mount.") }
        let name = withUnsafeBytes(of: &fs.f_fstypename) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
        // getattrlist packs a four-byte length followed by an unaligned off_t.
        var request = attrlist()
        request.bitmapcount = UInt16(ATTR_BIT_MAP_COUNT)
        request.volattr = attrgroup_t(ATTR_VOL_INFO) | attrgroup_t(ATTR_VOL_MINALLOCATION)
        var bytes = [UInt8](repeating: 0, count: 12)
        var minimum: Int64 = 0
        bytes.withUnsafeMutableBytes { raw in
            if getattrlist(folder.path, &request, raw.baseAddress!, raw.count, 0) == 0,
               raw.loadUnaligned(as: UInt32.self) == 12 {
                minimum = raw.loadUnaligned(fromByteOffset: 4, as: Int64.self)
            }
        }
        let unit = minimum > 0 ? UInt64(minimum) : max(4096, UInt64(fs.f_bsize))
        return VolumeLayout(unit: unit, exFAT: name.lowercased() == "exfat")
    }

    func cost(_ files: Tree) throws -> UInt64 {
        guard unit > 0 else { throw Failure("Invalid allocation size") }
        var total: UInt64 = 0
        for entry in files.values {
            let size = entry.size
            let remainder = size % unit
            let padding = entry.hash == nil ? unit : (remainder == 0 ? 0 : unit - remainder)
            let (rounded, overflow) = size.addingReportingOverflow(padding)
            // Retain a metadata allowance for small entries and non-payload files.
            let (next, sumOverflow) = total.addingReportingOverflow(rounded)
            guard !overflow, !sumOverflow, next <= UInt64.max - 4096 else { throw Failure("Invalid snapshot size") }
            total = next + 4096
        }
        return total
    }
}

private func amount(_ bytes: UInt64) -> String {
    ByteCountFormatter.string(fromByteCount: Int64(clamping: bytes), countStyle: .file)
}

private final class WriteContext {
    var phase = "Preparing local state"
    var volume: URL
    var file = 0
    init(_ state: URL) { volume = state }

    func begin(_ name: String, _ folder: URL) {
        phase = name
        volume = folder
        file = 0
    }

    func failure(_ error: Error, capacity: (URL) throws -> UInt64, recovery: Bool) -> Failure? {
        var cause: NSError? = error as NSError
        var issue: String?
        for _ in 0..<12 {
            guard let e = cause else { break }
            if e.domain == NSPOSIXErrorDomain {
                if e.code == ENOSPC { issue = "No space left (POSIX ENOSPC \(e.code))" }
                if e.code == EDQUOT { issue = "Quota exceeded (POSIX EDQUOT \(e.code))" }
                if issue != nil { break }
            } else if e.domain == NSCocoaErrorDomain && e.code == NSFileWriteOutOfSpaceError {
                issue = "Out of space (Cocoa \(e.code))"
            }
            cause = e.userInfo[NSUnderlyingErrorKey] as? NSError
        }
        guard let issue = issue else { return nil }
        let position = file > 0 ? " · file #\(file)" : ""
        let available = (try? capacity(volume)).map { amount($0) + " free at recheck" } ?? "Free space unavailable"
        let action = recovery ? "Keep DJ apps closed and run Status for recovery." : "Check free space and quotas before retrying."
        return Failure("\(phase)\(position) · \(issue). \(available). \(action)", 5)
    }
}

private func requireSpace(_ copies: [(URL, UInt64, String)], capacity: (URL) throws -> UInt64,
                          report: (String) -> Void) throws {
    var totals: [dev_t: UInt64] = [:]
    for (folder, bytes, role) in copies {
        var info = stat()
        guard stat(folder.path, &info) == 0 else { throw Failure("Storage unavailable. Check mounted volumes.") }
        let (required, overflow) = (totals[info.st_dev] ?? 16 * 1024 * 1024).addingReportingOverflow(bytes)
        let free = try capacity(folder)
        guard !overflow, required <= free else {
            throw Failure("Insufficient space · \(role). Need \(amount(required)) including staging and reserve, \(amount(free)) available. Free space and retry.", 5)
        }
        totals[info.st_dev] = required
        report("\(role) · estimated \(amount(required)) including reserve · \(amount(free)) free")
    }
}

// Explain a denied read. Other errors keep their system code for diagnosis.
private func readError(_ url: URL, _ code: Int32) -> Error {
    guard code == EACCES || code == EPERM else { return LocalVolume.posix(code) }
    return Failure("No permission to read " + url.lastPathComponent + ". Check the file and Privacy & Security → Files and Folders.")
}

public struct Sync {
    public var progress: ((TransferProgress) -> Void)?
    var cloud: SnapshotTransport?
    var directSSD = false
    var ssdVolume: UUID?
    public var control: TransferControl?
    var volumeCheck: () throws -> Void = {}
    var layout: (URL) throws -> VolumeLayout = VolumeLayout.read
    var capacity: (URL) throws -> UInt64 = { folder in
        let stats = try fm.attributesOfFileSystem(forPath: folder.path)
        guard let free = stats[.systemFreeSize] as? NSNumber else { throw Failure("Cannot check available storage") }
        return free.uint64Value
    }
    var translatesPermissions: (URL) throws -> Bool = { folder in
        try folder.resourceValues(forKeys: [.volumeIsLocalKey]).volumeIsLocal == false
    }
    var replayChanges: ([URL], UInt64) -> Set<String>? = EventReplay.changes
    var checkpoint: (String) throws -> Void = { _ in }
    var exclusiveRename: (String, String) -> Int32 = { renamex_np($0, $1, UInt32(RENAME_EXCL)) }
    var settle: (URL) throws -> Void = LocalVolume.settle
    var replacementProblem: (URL) -> String? = LocalVolume.replacementProblem

    var repo: URL
    let local, state: URL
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

    // Foundation can omit ._ entries. Inspect the transport directory itself
    // before deciding whether an extra file is a generated companion.
    private func transportNames(_ folder: URL) throws -> [String] {
        guard let directory = opendir(folder.path) else { throw Failure("Cannot inspect exFAT folder.") }
        defer { closedir(directory) }
        var result = [String]()
        while true {
            errno = 0
            guard let item = readdir(directory) else {
                if errno != 0 { throw Failure("Cannot enumerate exFAT folder.") }
                return result
            }
            let length = Int(item.pointee.d_namlen)
            let name = withUnsafeBytes(of: &item.pointee.d_name) {
                String(bytes: $0.prefix(length), encoding: .utf8)
            }
            guard let name = name else { throw Failure("Invalid exFAT filename encoding.") }
            if name != "." && name != ".." { result.append(name) }
        }
    }

    func scan(_ root: URL, transport: Bool = false, pass: QuickScan? = nil, prefix: String = "", baseline: Tree? = nil, meter: TransferMeter? = nil) throws -> Tree {
        var tree = Tree()
        // Reuse a single buffer for every file in this scan. Darwin.read
        // does not accumulate autoreleased Foundation Data in a long job.
        let buffer = UnsafeMutableRawBufferPointer.allocate(byteCount: 1024 * 1024, alignment: 64)
        defer { buffer.deallocate() }
        func visit(_ url: URL, _ key: String) throws {
            try control?.poll()
            var info = stat()
            guard lstat(url.path, &info) == 0 else { throw readError(url, errno) }
            let mode = Int(info.st_mode & 0o7777)
            guard tree[key] == nil else { throw Failure("Two names differ only in their encoding: " + url.lastPathComponent) }
            switch info.st_mode & S_IFMT {
            case S_IFDIR:
                tree[key] = Entry(mode: mode, size: 0, hash: nil)
                let names = try transport ? transportNames(url) : fm.contentsOfDirectory(atPath: url.path)
                for name in names where !isFinderMetadata(name) {
                    try autoreleasepool { try visit(url.child(name), key + "/" + name) }
                }
            case S_IFREG:
                let stamp = FileStamp(info)
                if let hit = pass?.reuse(url.path, stamp: stamp, entry: baseline?[prefix + key]) {
                    meter?.file(cachedSize: hit.size)
                    tree[key] = hit
                    return
                }
                let fd = open(url.path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
                guard fd >= 0 else { throw readError(url, errno) }
                defer { close(fd) }
                var opened = stat()
                guard fstat(fd, &opened) == 0, opened.st_mode & S_IFMT == S_IFREG,
                      opened.st_dev == info.st_dev, opened.st_ino == info.st_ino else {
                    throw Failure("A file changed before hashing: " + url.lastPathComponent + ". Retry with DJ apps closed.")
                }
                var hash = SHA256()
                var size: UInt64 = 0
                while true {
                    try control?.poll()
                    let n = Darwin.read(fd, buffer.baseAddress, buffer.count)
                    if n == 0 { break }
                    if n < 0 {
                        let code = errno
                        if code == EINTR { continue }
                        throw NSError(domain: NSPOSIXErrorDomain, code: Int(code))
                    }
                    hash.update(bufferPointer: UnsafeRawBufferPointer(start: buffer.baseAddress, count: n))
                    size += UInt64(n)
                    meter?.add(UInt64(n))
                }
                if pass != nil {
                    var after = stat()
                    guard lstat(url.path, &after) == 0, FileStamp(after) == stamp, size == stamp.size else {
                        throw Failure("A file changed during hashing: " + url.lastPathComponent + ". Retry with DJ apps closed.")
                    }
                }
                meter?.file()
                tree[key] = Entry(mode: mode, size: size, hash: Data(hash.finalize()).base64EncodedString())
            default: throw Failure("Unsupported file or link: " + url.lastPathComponent)
            }
        }
        try visit(root, "")
        return tree
    }

    public func execute(_ args: [String]) throws {
        let activity = ProcessInfo.processInfo.beginActivity(options: [.idleSystemSleepDisabled], reason: "RB Sync transfer")
        defer { ProcessInfo.processInfo.endActivity(activity) }
        let context = WriteContext(state)
        do {
            try transfer(args, context: context)
        } catch {
            if (error as? Failure)?.code == 9, ssdVolume != nil,
               let job: SSDJob = try? state.child("ssd-transfer.json").read() {
                try state.child("ssd-stop.json").save(job.token)
            }
            if let problem = context.failure(error, capacity: capacity,
                    recovery: (try? state.child("pending.json").exists()) == true) {
                throw problem
            }
            if (try? state.child("pending.json").exists()) == true, !(error is Failure) {
                throw Failure("Transfer interrupted. Keep DJ apps closed, reconnect the share and run Status. " + error.localizedDescription, 6)
            }
            throw error
        }
    }

    static func initializeRepository(_ repo: URL, identifier: UUID) throws {
        guard try repo.exists(), try fm.contentsOfDirectory(atPath: repo.path).allSatisfy(isFinderMetadata) else {
            throw Failure("Choose an empty repository directory.")
        }
        try repo.child("snapshots").make()
        try repo.child("HEAD.json").save(nil as UUID?)
        try repo.child("repository.json").save(identifier)
    }

    private func transfer(_ requested: [String], context: WriteContext) throws {
        var args = requested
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
        let paths = ([repo, state] + roots).map { $0.standardizedFileURL.resolvingSymlinksInPath().path.lowercased() + "/" }
        guard !paths.contains("//") else { throw Failure("Cannot sync filesystem root") }
        for path in paths where paths.filter({ $0.hasPrefix(path) }).count != 1 {
            throw Failure("Choose separate, non-overlapping directories")
        }
        guard try repo.exists() else { throw Failure("Repository unavailable. Local library may be stale.") }
        try volumeCheck()
        let destinationLayout = try layout(repo)
        let syntheticModes = try translatesPermissions(repo) || destinationLayout.exFAT
        let target = directSSD ? "External SSD" : "Repository"
        let targetInfo = target + (destinationLayout.exFAT ? " · exFAT" : "") + " · allocation \(destinationLayout.unit) bytes"
        let config = repo.child("repository.json"), head = repo.child("HEAD.json")
        let repository: UUID = args == ["init"] ? UUID() : try config.read()
        // A share or exFAT volume may synthesize every file mode. Only the transport tree can
        // differ in permissions. Staging and active trees still match exactly.
        let cacheFile = state.child("quick-v1.json")
        let meter = progress.map { TransferMeter(sink: $0) }
        var copier: SSDCopy?
        func prepareDirectory(_ url: URL) throws {
            if let copier = copier { try copier.directory(url) }
            else { try url.make() }
        }
        // `local` marks copies between folders on this Mac. Those can share
        // storage on APFS. A resumed file is compared block by block instead.
        func copy(_ source: URL, to destination: URL, local: Bool = false) throws {
            try LocalVolume.walk(source, to: destination, directory: prepareDirectory) { from, target in
                try control?.poll()
                if local, try !target.exists(), LocalVolume.clone(from, to: target) {
                    if let meter = meter, let entry = try? fm.attributesOfItem(atPath: target.path)[.size] as? NSNumber {
                        meter.add(entry.uint64Value)
                        meter.file()
                    }
                } else if let copier = copier {
                    try copier.copy(from, to: target, meter: meter, checkpoint: checkpoint)
                } else if let meter = meter {
                    try meter.copy(from, to: target)
                } else {
                    try LocalVolume.copyFile(from, to: target)
                }
            }
        }
        var lastScan: QuickScan?
        func combined(_ locations: [URL], transport: Bool = false, quick: Snapshot? = nil) throws -> Tree? {
            let pass = locations == roots ? QuickScan() : nil
            if let pass = pass {
                lastScan = pass
                if let quick = quick {
                    pass.prepare(file: cacheFile, repository: repository, snapshot: quick.id,
                                 roots: roots, replay: replayChanges)
                }
            }
            var result = Tree()
            for (root, path) in zip(roots, locations) where try path.exists() {
                let prefix = key(root)
                for (relative, entry) in try scan(path, transport: transport, pass: pass, prefix: prefix, baseline: quick?.files, meter: meter) {
                    result[prefix + relative] = entry
                }
            }
            return result.isEmpty ? nil : result
        }
        func verifiedRemote(_ paths: [URL], _ expected: Tree) throws -> Bool {
            guard var actual = try combined(paths, transport: destinationLayout.exFAT) else { return false }
            if destinationLayout.exFAT {
                // Ignore only generated AppleDouble companions on the transport.
                // A file explicitly in the manifest must always match its checksum.
                for path in actual.keys where expected[path] == nil {
                    guard let slash = path.lastIndex(of: "/"), actual[path]?.hash != nil else { return false }
                    let name = path[path.index(after: slash)...]
                    let companion = String(path[...slash]) + String(name.dropFirst(2))
                    guard name.hasPrefix("._"), name.count > 2, expected[companion] != nil,
                          let i = roots.firstIndex(where: { path.hasPrefix(key($0) + "/") }) else { return false }
                    let relative = String(path.dropFirst(key(roots[i]).count + 1))
                    let sidecar = try checkedPath(relative, below: paths[i])
                    let handle = try FileHandle(forReadingFrom: sidecar)
                    defer { try? handle.close() }
                    guard try handle.read(upToCount: 8) == Data([0,5,22,7,0,2,0,0]) else { return false }
                    actual.removeValue(forKey: path)
                }
            }
            guard actual.count == expected.count else { return false }
            if !syntheticModes { return actual == expected }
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
        let snapshots = repo.child("snapshots")
        if args == ["init"] {
            context.begin("Initializing repository", repo)
            try Self.initializeRepository(repo, identifier: repository)
            report("Repository initialized")
            return
        }
        // A damaged marker needs a decision, not a retry or a new repository.
        func intact<T: Decodable>(_ url: URL, _ name: String) throws -> T {
            do { return try url.read() }
            catch is DecodingError {
                throw Failure(name + " is damaged. Keep every copy unchanged and follow the recovery guide.", 6)
            }
        }
        let current: UUID? = try intact(head, "The repository index HEAD.json")
        func folder(_ id: UUID) -> URL { snapshots.child(id.uuidString) }
        func manifest(_ id: UUID) throws -> Snapshot {
            let dir = folder(id)
            let marker: UUID = try dir.child("COMPLETE").read()
            var snapshot: Snapshot = try dir.child("manifest.json").read()
            guard marker == id, snapshot.id == id else { throw Failure("Invalid snapshot") }
            if let digest = snapshot.digest, digest != fingerprint(snapshot.files) {
                throw Failure("Manifest checksum mismatch")
            }
            if let links = snapshot.origins {
                guard snapshot.digest != nil, links.allSatisfy({ snapshot.files[$0.key]?.hash != nil && $0.value.snapshot != id }) else {
                    throw Failure("Invalid payload reference")
                }
            }
            snapshot.files = withoutFinderMetadata(snapshot.files)
            snapshot.origins = snapshot.origins?.filter { snapshot.files[$0.key] != nil }
            return snapshot
        }
        func source(_ snapshot: Snapshot, path: String) throws -> URL {
            if let cloud = cloud { return try cloud.fetch(snapshot, path: path) }
            let address = snapshot.origins?[path] ?? Origin(snapshot: snapshot.id, path: path)
            return try payloadPath(address.path, in: folder(address.snapshot))
        }
        // Keep the normal path proportional to the number of source versions,
        // not one SMB stat request per unchanged track.
        func checkOrigins(_ snapshot: Snapshot) throws {
            guard let links = snapshot.origins else { return }
            for id in Set(links.values.map(\.snapshot)) {
                let marker: UUID = try folder(id).child("COMPLETE").read()
                guard marker == id else { throw Failure("Missing source snapshot. Run Verify.") }
            }
        }
        func verifyAll(_ snapshot: Snapshot) throws {
            meter?.begin("Verifying stored SHA-256 checksums", tree: snapshot.files)
            try checkOrigins(snapshot)
            if cloud == nil && snapshot.origins == nil {
                guard try verifiedRemote(roots.map { stored(folder(snapshot.id), $0) }, snapshot.files)
                else { throw Failure("Corrupt snapshot") }
                return
            }
            for (path, entry) in snapshot.files where entry.hash != nil {
                let url = try source(snapshot, path: path)
                guard let actual = try scan(url, meter: meter)[""], actual.hash == entry.hash, actual.size == entry.size else {
                    throw Failure("Storage checksum mismatch. Keep local copies and inspect the repository.")
                }
            }
        }
        func localURL(_ path: String) throws -> URL {
            for root in roots {
                let prefix = key(root) + "/"
                if path.hasPrefix(prefix) { return try checkedPath(String(path.dropFirst(prefix.count)), below: root) }
            }
            throw Failure("Unknown local root")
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
        guard lock >= 0 else {
            if errno == ENOSPC || errno == EDQUOT { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
            throw Failure("Cannot open local lock")
        }
        defer { close(lock) }
        guard flock(lock, LOCK_EX | LOCK_NB) == 0 else { throw Failure("Another sync is active") }
        let file = state.child("state.json")
        var device: State = try file.exists() ? intact(file, "The local state") : State(repository: repository, device: UUID())
        guard device.repository == repository else { throw Failure("Different repository") }
        device.files = device.files.map(withoutFinderMetadata)
        let record = state.child("ssd-transfer.json")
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
            context.begin("Writing local recovery journal", state)
            try journal.save(transfer)
            try LocalVolume.flush(journal)
            if ssdVolume != nil && transfer.kind == .install { try fm.removeItem(at: record) }
        }
        func commit(_ transfer: PendingTransfer) throws {
            context.begin("Saving local state", state)
            device.receipt = transfer.token
            try file.save(device)
            try LocalVolume.flush(file)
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
                if old == new && active == old && spare == nil { continue }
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
            try control?.poll(final: true)
            var pending: PendingTransfer = try journal.read()
            pending.before = pending.before.map(withoutFinderMetadata)
            pending.after = withoutFinderMetadata(pending.after)
            guard pending.repository == repository, pending.paths == pathsInOrder else {
                throw Failure("Recovery pending. Reconnect the original repository and folders in the same order.", 6)
            }
            var unfinished: SSDJob?
            if ssdVolume != nil, try record.exists() {
                let job: SSDJob = try record.read()
                guard job.token == pending.token, job.repository == repository, job.volume == ssdVolume,
                      job.snapshot == pending.snapshot, job.paths == pending.paths else { throw Failure("SSD recovery mismatch.", 6) }
                if pending.kind == .install { try fm.removeItem(at: record) }
                else { unfinished = job }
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
                        guard snapshot.files == pending.after else { throw Failure("Publication mismatch", 6) }
                        try verifyAll(snapshot)
                        device.base = id
                        device.files = pending.after
                        try commit(pending)
                        if unfinished != nil { try fm.removeItem(at: record); unfinished = nil }
                        break
                    }
                    if id == device.base { break }
                    next = snapshot.parent
                }
                try volumeCheck()
                try pending.release(mutex)
                // A failed HEAD update can leave the verified payload in snapshots.
                // Reclaim only our own unpublished directory, never a published ancestor.
                if let job = unfinished, job.head == current, job.base == device.base,
                   try folder(job.snapshot).exists() {
                    let source = folder(job.snapshot)
                    let partial = repo.child(".RB-Partial-" + job.snapshot.uuidString)
                    let saved: Snapshot = try source.child("manifest.json").read()
                    let refused = Failure("Cannot recover unpublished SSD copy. Preserve the SSD and local state.", 6)
                    guard saved.id == job.snapshot, saved.parent == current, saved.files == pending.after,
                          job.after == fingerprint(saved.files), try head.read() as UUID? == current else { throw refused }
                    do { try LocalVolume.moveExclusively(source, to: partial, rename: exclusiveRename) } catch { throw refused }
                }
            }
            try fm.removeItem(at: journal)
            throw Failure("Recovered an interrupted transfer. No further action ran. Review Status and backups, then retry.", 6)
        }
        let confirmations = repo.child("devices")
        let mediaDigests = Dictionary(uniqueKeysWithValues: media.map { url -> (String, String) in
            let text = repository.uuidString + "\0" + url.standardizedFileURL.path.precomposedStringWithCanonicalMapping
            return (url.lastPathComponent, Data(SHA256.hash(data: Data(text.utf8))).base64EncodedString())
        })
        func confirm(_ snapshot: Snapshot, matches: Bool, audit: Bool? = nil) throws {
            if !(try file.exists()) { try file.save(device) }
            context.begin(target + " · saving verification", repo)
            try fm.createDirectory(at: confirmations, withIntermediateDirectories: true)
            let url = confirmations.child(device.device.uuidString + ".json")
            let previous: Confirmation? = try? url.read()
            let failedAudit = previous?.snapshot == snapshot.id && previous?.audit == false
            let stamp = Confirmation(snapshot: snapshot.id, digest: snapshot.treeDigest, checked: Date(), matches: matches,
                                     audit: audit ?? (failedAudit ? false : nil), folders: mediaDigests)
            try url.save(stamp)
        }
        func summary(_ snapshot: Snapshot) throws -> String {
            let hash = snapshot.treeDigest
            var lines = ["HEAD \(snapshot.id.uuidString.prefix(8)) · SHA-256 \(hash.prefix(12))…"]
            let storage = directSSD ? "SSD" : cloud == nil ? "NAS" : "cloud"
            var otherDevices = 0
            if try confirmations.exists() {
                let peers = try fm.contentsOfDirectory(atPath: confirmations.path)
                for name in peers.sorted() where name.hasSuffix(".json") {
                    guard let peer = UUID(uuidString: String(name.dropLast(5))) else { continue }
                    let label = peer == device.device ? "This Mac" : "Mac " + String(name.prefix(6))
                    guard let stamp: Confirmation = try? confirmations.child(name).read() else {
                        lines.append(label + " · unreadable receipt")
                        continue
                    }
                    if peer != device.device { otherDevices += 1 }
                    let same = stamp.snapshot == snapshot.id && stamp.digest == hash
                    let status: String
                    if !same { status = "older or different snapshot" }
                    else if stamp.audit == false { status = storage + " check failed" }
                    else if !stamp.matches { status = "local differences" }
                    else { status = stamp.audit == true ? "local + \(storage) verified" : "local matched HEAD" }
                    lines.append("\(label) · \(status) · \(stamp.checked.formatted())")
                    let moved = (stamp.folders ?? [:]).filter { mediaDigests[$0.key] != nil && mediaDigests[$0.key] != $0.value }.keys
                    if peer != device.device, !moved.isEmpty {
                        lines.append("\(label) · different absolute path: " + moved.sorted().joined(separator: ", ") + ". Tracks may not load.")
                    }
                }
            }
            if otherDevices == 0 { lines.append(cloud == nil ? "Second Mac unconfirmed" : "Cloud receipts are local to this session") }
            guard try head.read() as UUID? == snapshot.id else { throw Failure("HEAD changed. Refresh Status.") }
            return lines.joined(separator: "\n")
        }
        func finish(_ snapshot: Snapshot, _ message: String) {
            lastScan?.persist(file: cacheFile, repository: repository, snapshot: snapshot.id, roots: roots)
            do {
                try confirm(snapshot, matches: true)
                report(message)
            } catch {
                report(message + " · Could not record device check. Run Verify again.")
            }
        }
        report("Base " + (device.base?.uuidString ?? "none") + " · HEAD " + (current?.uuidString ?? "empty"))
        let published = try current.map(manifest)
        let forgotten = state.child("forgotten-ssd-downloads.json")
        func forgottenTokens() throws -> [UUID] {
            try forgotten.exists() ? forgotten.read() : []
        }
        if args == ["status"] {
            var status = "Base " + (device.base.map { String($0.uuidString.prefix(8)) } ?? "none")
            status += try published.map { " · " + (try summary($0)) } ?? " · HEAD empty"
            if try mutex.exists() {
                status += "\nPublication lock present. Another Mac may be publishing. If all Macs are idle, follow the recovery guide."
            }
            var backups = Set<String>()
            for root in roots {
                let parent = root.deletingLastPathComponent()
                for name in (try? fm.contentsOfDirectory(atPath: parent.path)) ?? [] where name.hasPrefix("RB-Backup-") {
                    backups.insert(parent.child(name).path)
                }
            }
            if !backups.isEmpty { status += "\nRetained local backup folders: \(backups.count). Review before deleting." }
            if ssdVolume != nil {
                let active: SSDJob? = try record.exists() ? record.read() : nil
                let other = try ExternalSSD.otherPartials(repo, excluding: active?.snapshot)
                var abandoned = 0
                for token in try forgottenTokens() where token != active?.token {
                    for (i, root) in roots.enumerated() {
                        let stage = root.deletingLastPathComponent().child("RB-Backup-\(token.uuidString)-\(i)")
                        if try stage.exists() { abandoned += 1 }
                    }
                }
                if abandoned > 0 { status += "\nForgotten local staging folders: \(abandoned). Review before cleanup." }
                if active != nil { status += "\nUnfinished copy on this Mac · Resume or review before forgetting." }
                if other > 0 { status += "\nOther partial SSD uploads: \(other). Check the other Mac before cleanup." }
            }
            report(status)
            return
        }
        try check()
        var paused: SSDJob?
        if ssdVolume != nil, try record.exists(), args != ["verify"] {
            if args == ["forgetSSD"] {
                if let job: SSDJob = try? record.read(), job.command != ["push"] {
                    var tokens = try forgottenTokens()
                    if !tokens.contains(job.token) {
                        tokens.append(job.token)
                        try forgotten.save(Array(tokens.suffix(128)))
                    }
                }
                try fm.removeItem(at: record)
                report("Transfer forgotten. Partial files retained.")
                return
            }
            let job: SSDJob = try record.read()
            guard job.volume == ssdVolume, job.repository == repository, job.head == current,
                  job.base == device.base, job.paths == pathsInOrder,
                  job.command == ["push"] || job.command == ["pull"] || job.command == ["restore", job.snapshot.uuidString] else {
                throw Failure("SSD, folders or version changed. Check the setup before resuming.")
            }
            guard args == ["resumeSSD"] || args == job.command else { throw Failure("Resume or forget the interrupted SSD transfer first.") }
            args = job.command
            paused = job
            report("Resuming SSD transfer · checking existing blocks")
        } else if args == ["resumeSSD"] || args == ["forgetSSD"] {
            throw Failure("No interrupted SSD transfer.")
        }
        if ssdVolume != nil {
            copier = SSDCopy(resume: paused != nil)
            copier?.nextFile = { context.file += 1 }
            var disk = stat()
            guard stat(repo.path, &disk) == 0 else { throw Failure("Cannot inspect SSD.") }
            let deviceID = disk.st_dev
            var budget = 0, deadline = 0.0
            copier?.monitor = { bytes in
                try control?.poll()
                if bytes == 0 {
                    var currentDisk = stat()
                    guard stat(repo.path, &currentDisk) == 0, currentDisk.st_dev == deviceID else {
                        throw Failure("SSD disconnected or replaced.", 8)
                    }
                }
                let now = ProcessInfo.processInfo.systemUptime
                budget -= bytes
                if budget <= 0 || now >= deadline {
                    try volumeCheck()
                    if bytes > 0 || context.file > 0 {
                        let free = try capacity(context.volume)
                        guard free >= 16 * 1024 * 1024 else {
                            throw Failure(context.phase + " · only " + amount(free) + " free. Restore the 16 MiB reserve before resuming.", 5)
                        }
                        budget = 32 * 1024 * 1024
                    } else { budget = 1 }
                    deadline = now + 2
                }
            }
        }
        if args == ["launch"] && current == nil { throw Failure("Publish the first snapshot before launching.") }
        if args == ["automatic"] && device.base == nil { throw Failure("Sync manually before enabling automatic publication.") }
        if let snapshot = published, device.base == current, device.files != snapshot.files {
            throw Failure("Stored baseline differs from the published manifest. Check the repository before syncing.", 7)
        }
        let previous = published?.traktor ?? []
        let adding = Set(previous).isSubset(of: versions)
        if current != nil && previous != versions && !(args == ["push"] && adding) {
            throw Failure("Match the published Traktor profiles (\(previous.joined(separator: ", "))). To add profiles, use Publish on the current Mac.")
        }
        if (published?.media ?? names) != names {
            throw Failure("Media folder names must match the published setup. Use a new repository and state to change the set.")
        }
        // Cloned files need a directory entry but no second copy of their data.
        func cloned(_ tree: Tree, shared: Set<String>, when reused: (String, Entry) -> String? = { path, _ in path }) -> Tree {
            guard !shared.isEmpty else { return tree }
            var result = tree
            for (path, entry) in tree where entry.hash != nil {
                guard let source = reused(path, entry),
                      let root = roots.first(where: { source.hasPrefix(key($0) + "/") }), shared.contains(key(root)) else { continue }
                result[path] = Entry(mode: entry.mode, size: 0, hash: entry.hash)
            }
            return result
        }
        // Only a launch at the same HEAD can use cached local checksums.
        // Never allow cache hits to authorize publication, recovery or a swap.
        let launch = args == ["launch"]
        let publishes = args == ["push"] || args == ["automatic"] || (args == ["sync"] && device.base == current)
        func inventory() throws {
            if publishes && destinationLayout.exFAT { context.begin(target + " · checking file names", repo) }
            try (meter ?? TransferMeter(sink: { _ in })).inventory(roots, control: control,
                destination: publishes && destinationLayout.exFAT ? repo : nil)
        }
        let quick = launch && device.base == current ? published : nil
        if let snapshot = quick {
            meter?.begin("Quick Sync · checking local files", tree: snapshot.files)
        } else {
            try inventory()
        }
        let original: Tree?
        do { original = try combined(roots, quick: quick) }
        catch {
            // The quick pass stops at the first unreadable file. List them all.
            if quick != nil, (error as? Failure)?.code != 9 { try inventory() }
            throw error
        }
        func startCopy(_ command: [String], _ snapshot: Snapshot, _ token: UUID) throws {
            guard let volume = ssdVolume else { return }
            try control?.poll()
            try volumeCheck()
            let job = SSDJob(volume: volume, repository: repository, token: token, snapshot: snapshot.id,
                             head: current, base: device.base, paths: pathsInOrder, command: command,
                             before: original.map(fingerprint), after: snapshot.treeDigest)
            if let paused = paused {
                guard paused == job else { throw Failure("SSD transfer no longer matches the original files.") }
                if try state.child("ssd-stop.json").exists() { try fm.removeItem(at: state.child("ssd-stop.json")) }
            } else {
                context.begin("Saving local resume record", state)
                try record.save(job)
                try LocalVolume.flush(record)
            }
        }
        if let paused = paused, paused.before != original.map(fingerprint) {
            throw Failure("Local files changed since interruption. Check changes before starting a new transfer.")
        }
        meter?.begin("Comparing local and published versions")
        if args == ["verify"] {
            guard let snapshot = published else { throw Failure("No published snapshot") }
            guard original == snapshot.files else {
                try confirm(snapshot, matches: false)
                throw Failure("Local files differ from HEAD. Check local edits or pull before verifying.", 7)
            }
            report("Checking all stored files against SHA-256…")
            do {
                try verifyAll(snapshot)
            } catch {
                try? confirm(snapshot, matches: true, audit: false)
                throw error
            }
            try check()
            meter?.begin("Rechecking local files", tree: original)
            guard try head.read() as UUID? == current, try config.read() as UUID == repository,
                  try combined(roots) == original else { throw Failure("Setup changed during verification. Retry.", 7) }
            lastScan?.persist(file: cacheFile, repository: repository, snapshot: snapshot.id, roots: roots)
            try confirm(snapshot, matches: true, audit: true)
            report("Local and storage checks passed · " + (try summary(snapshot)))
            return
        }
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
        func conflict() -> Failure {
            guard changed else { return Failure("Conflict. Another Mac published a newer version. This Mac has no edits. Pull first.", 4) }
            guard let prior = device.files else {
                return Failure("Conflict. This Mac has files that were never synced with this repository. Back them up, then use restore <id> to replace them.", 4)
            }
            let edits: [String] = roots.compactMap { root in
                let prefix = key(root) + "/"
                let paths = Set((original ?? [:]).keys).union(prior.keys).filter { $0.hasPrefix(prefix) && original?[$0] != prior[$0] }
                return paths.isEmpty ? nil : "\(root.lastPathComponent) (\(paths.count))"
            }
            return Failure("Conflict. Both this Mac and the repository changed. Changed items here: " + (edits.isEmpty ? "folder setup" : edits.joined(separator: ", "))
                + ". Nothing was replaced. Back up local changes, then use restore <id> to explicitly select a snapshot.", 4)
        }
        if let snapshot = published, !behind && !restore && original == snapshot.files {
            guard try head.read() as UUID? == current else { throw conflict() }
            if launch {
                lastScan?.persist(file: cacheFile, repository: repository, snapshot: snapshot.id, roots: roots)
                report("Quick Sync · \(lastScan?.hits ?? 0) cached · 0 files transferred")
            } else {
                finish(snapshot, "Up to date · SHA-256 matched · 0 files transferred")
            }
            return
        }
        if let snapshot = published, changed && original != snapshot.files && (behind || args == ["pull"] || args == ["launch"]) {
            try? confirm(snapshot, matches: false)
        }
        if args == ["automatic"] && !changed { report("No local changes"); return }
        if args == ["launch"] && !behind {
            guard roots.allSatisfy({ original?[key($0)] != nil }) else { throw Failure("Missing local folder. Check the setup before launching.") }
            guard try head.read() as UUID? == current else { throw conflict() }
        }
        if args == ["automatic"] || args == ["push"] || (args == ["sync"] && !behind) {
            guard !behind else { throw conflict() }
            guard let files = original, roots.allSatisfy({ files[key($0)] != nil }), files.contains(where: { $0.key.hasPrefix("/") && $0.value.hash != nil }) else { throw Failure("Missing or empty library") }
            for version in versions {
                guard files[version + "/collection.nml"]?.hash != nil else {
                    throw Failure("Select the \(version) Root Directory containing collection.nml.")
                }
            }
            if !changed { report("Up to date"); return }
            let id = paused?.snapshot ?? UUID()
            let token = paused?.token ?? UUID()
            var dir = copier == nil ? folder(id) : repo.child(".RB-Partial-" + id.uuidString)
            let links = references(for: files, parent: published)
            let snapshot = Snapshot(id: id, parent: current, created: Date(), media: names, traktor: versions,
                                    files: files, origins: links.isEmpty ? nil : links, digest: fingerprint(files))
            try checkOrigins(snapshot)
            let delta = files.filter { links[$0.key] == nil }
            let fullCost = try destinationLayout.cost(delta)
            let cost = try copier?.remaining(fullCost, at: dir) ?? fullCost
            let metadataBytes = UInt64(try JSONEncoder().encode(snapshot).count)
            // A dedicated SSD already has a private, unpublished staging directory.
            // Avoid reserving another copy of the collection on the source Mac.
            let shared = Set(roots.filter { LocalVolume.supportsCloning(from: $0, to: state) }.map(key))
            let localCost = try directSSD ? 0 : layout(state).cost(cloned(delta, shared: shared))
            try requireSpace([(state, localCost, "Local staging"), (state, metadataBytes * 3, "Local state"),
                              (snapshots, cost, targetInfo), (snapshots, metadataBytes, targetInfo)],
                             capacity: capacity, report: report)
            context.begin("Preparing local staging", state)
            let stage = state.child(UUID().uuidString)
            try check()
            if !directSSD { try stage.make() }
            defer { if !directSSD { try? fm.removeItem(at: stage) } }
            try startCopy(["push"], snapshot, token)
            context.begin(target + " · preparing upload", repo)
            try prepareDirectory(dir)
            var publishing = false
            defer {
                if copier == nil, !publishing, (try? config.read() as UUID) == repository,
                   (try? dir.child("COMPLETE").exists()) == false {
                    try? fm.removeItem(at: dir)
                }
            }
            if links.isEmpty {
                if !media.isEmpty {
                    if !directSSD { try stage.child("media").make() }
                    try prepareDirectory(dir.child("media"))
                }
                if !directSSD {
                    context.begin("Local staging · copying files", state)
                    meter?.begin("Staging local files", tree: files)
                    for root in roots {
                        try check()
                        report("Staging " + root.lastPathComponent)
                        try copy(root, to: stored(stage, root), local: true)
                    }
                    meter?.begin("Verifying staged checksums", tree: files)
                    guard try combined(roots.map { stored(stage, $0) }) == files else { throw Failure("Local copy changed") }
                }
                context.begin(target + " · copying files", repo)
                meter?.begin(directSSD ? "Copying to SSD" : "Copying to repository", tree: files)
                for root in roots {
                    try check()
                    report("Uploading " + root.lastPathComponent)
                    try copy(directSSD ? root : stored(stage, root), to: stored(dir, root))
                    try checkpoint("uploaded")
                }
                meter?.begin(directSSD ? "Verifying SSD checksums" : "Verifying stored checksums", tree: files)
                guard try verifiedRemote(roots.map { stored(dir, $0) }, files) else { throw Failure("Upload verification failed") }
            } else {
                let changedFiles = delta.filter { $0.value.hash != nil }
                report("Uploading \(changedFiles.count) files · reusing \(links.count)")
                if !directSSD { meter?.begin("Staging and checking changes", tree: changedFiles) }
                context.begin("Local staging · copying changes", state)
                for (path, entry) in changedFiles where !directSSD {
                    let staged = try payloadPath(path, in: stage)
                    try fm.createDirectory(at: staged.deletingLastPathComponent(), withIntermediateDirectories: true)
                    try copy(localURL(path), to: staged, local: true)
                    guard try scan(staged)[""] == entry else { throw Failure("Staging verification failed") }
                }
                try check()
                context.begin(target + " · copying changes", repo)
                meter?.begin("Copying and checking changed files", tree: changedFiles)
                for (path, entry) in changedFiles {
                    let remote = try payloadPath(path, in: dir)
                    try fm.createDirectory(at: remote.deletingLastPathComponent(), withIntermediateDirectories: true)
                    let input = try directSSD ? localURL(path) : payloadPath(path, in: stage)
                    try copy(input, to: remote)
                    try checkpoint("uploaded")
                    guard let copy = try scan(remote)[""], copy.hash == entry.hash, copy.size == entry.size else {
                        throw Failure("Upload verification failed")
                    }
                }
            }
            meter?.begin("Writing snapshot metadata")
            let metadata = dir.child("manifest.json")
            context.begin(target + " · writing manifest", repo)
            try metadata.save(snapshot)
            let saved: Snapshot = try metadata.read()
            guard saved == snapshot else { throw Failure("Manifest verification failed") }
            try check()
            meter?.begin("Rechecking source checksums", tree: files)
            guard try combined(roots) == files else { throw Failure("Library changed during upload") }
            let pending = PendingTransfer(kind: .publish, token: token, repository: repository,
                                          snapshot: id, paths: pathsInOrder, before: nil, after: files)
            try check()
            meter?.begin("Finalizing snapshot")
            try cloud?.prepare(snapshot, directory: dir)
            try control?.poll(final: true)
            try volumeCheck()
            context.begin(target + " · flushing written data", repo)
            if cloud == nil { try settle(repo) }
            try writeJournal(pending)
            do {
                context.begin(target + " · locking publication", repo)
                try volumeCheck()
                try mutex.make()
            } catch {
                try fm.removeItem(at: journal)
                try volumeCheck()
                if try mutex.exists() { throw Failure("Publication locked. Check other writers before retrying.") }
                throw error
            }
            do {
                try mutex.child(pending.token.uuidString).make()
                try check()
                guard try head.read() as UUID? == current, try config.read() as UUID == repository else { throw conflict() }
                context.begin(target + " · finalizing snapshot", repo)
                try checkpoint("beforeComplete")
                try volumeCheck()
                if copier != nil {
                    let final = folder(id)
                    try LocalVolume.moveExclusively(dir, to: final, rename: exclusiveRename)
                    dir = final
                }
                publishing = true
                try dir.child("COMPLETE").save(id)
                if cloud == nil { try settle(repo) }
                context.begin(target + " · publishing HEAD", repo)
                try checkpoint("beforeHead")
                try volumeCheck()
                try check()
                guard try config.read() as UUID == repository, try mutex.child(pending.token.uuidString).exists(),
                      try head.read() as UUID? == current, try manifest(id) == snapshot else {
                    throw Failure("Publication interrupted. Check the original share and run Status.", 6)
                }
                try cloud?.publish(snapshot)
                try volumeCheck()
                try head.save(id)
                if cloud == nil { try settle(repo) }
                try checkpoint("afterHead")
                guard try head.read() as UUID? == id, try config.read() as UUID == repository else {
                    throw Failure("Unconfirmed publication. Reconnect and check Status.", 6)
                }
                device.base = id
                device.files = files
                try commit(pending)
                try volumeCheck()
                if ssdVolume != nil { try fm.removeItem(at: record) }
                try pending.release(mutex)
                try fm.removeItem(at: journal)
            } catch {
                if (try? volumeCheck()) != nil { try? pending.release(mutex) }
                throw error
            }
            let sent = delta.values.filter { $0.hash != nil }.count
            finish(snapshot, "Published \(id.uuidString) · \(sent) uploaded · \(links.count) reused")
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
        guard let snapshot = try (restore ? manifest(id) : published) else { throw Failure("No published snapshot") }
        if !restore && changed && original != snapshot.files && !(device.base == nil && original?.keys.allSatisfy { roots.map(key).contains($0) } == true) { throw conflict() }
        guard (snapshot.media ?? []) == names, (snapshot.traktor ?? []) == versions else { throw Failure("Snapshot folder configuration differs. Restore to a separate matching setup.") }
        try checkOrigins(snapshot)
        let pending = PendingTransfer(kind: .install, token: paused?.token ?? UUID(), repository: repository,
                                      snapshot: id, paths: pathsInOrder, before: original, after: snapshot.files)
        let stages = roots.indices.map { pending.backup(roots[$0], index: $0) }
        var unchanged = Set<Int>()
        var downloaded = 0, reused = 0
        let index = restore ? [:] : fileIndex(original ?? [:])
        // Prefer the same path, then any local file with the same checksum.
        func localMatch(_ path: String, _ entry: Entry) -> String? {
            guard !restore, let hash = entry.hash else { return nil }
            return original?[path]?.hash == hash ? path : index[hash]
        }
        var storage = [(state, UInt64(try JSONEncoder().encode(pending).count) +
                               UInt64(try JSONEncoder().encode(published?.files).count), "Local state")]
        for (i, root) in roots.enumerated() {
            guard let entries = part(snapshot.files, root) else { throw Failure("Missing snapshot root") }
            if !restore && entries == part(original, root) {
                unchanged.insert(i)
                reused += entries.values.filter { $0.hash != nil }.count
                continue
            }
            if let problem = replacementProblem(root) { throw Failure(problem) }
            let parent = root.deletingLastPathComponent()
            let shared = Set(try roots.filter { try $0.exists() && LocalVolume.supportsCloning(from: $0, to: parent) }.map(key))
            let incoming = Tree(uniqueKeysWithValues: entries.map { (key(root) + $0.key, $0.value) })
            let cost = try layout(parent).cost(cloned(incoming, shared: shared, when: localMatch))
            storage.append((parent, try copier?.remaining(cost, at: stages[i]) ?? cost, "Local staging · folder #\(i + 1)"))
        }
        try requireSpace(storage, capacity: capacity, report: report)
        try startCopy(restore ? ["restore", id.uuidString] : ["pull"], snapshot, pending.token)
        var journalStarted = false
        defer {
            if copier == nil && !journalStarted && (try? journal.exists()) == false {
                for stage in stages { try? fm.removeItem(at: stage) }
            }
        }
        let installs = roots.indices.filter { !unchanged.contains($0) }
        var installedFiles = Tree()
        if meter != nil {
            for i in installs {
                if let entries = part(snapshot.files, roots[i]) {
                    for (relative, entry) in entries { installedFiles[key(roots[i]) + relative] = entry }
                }
            }
        }
        meter?.begin(directSSD ? "Preparing local copies from SSD" : "Preparing local copies", tree: installedFiles)
        if !destinationLayout.exFAT && cloud == nil && snapshot.origins == nil && (restore || original == nil || original?.values.contains(where: { $0.hash != nil }) == false) {
            let sources = roots.map { stored(folder(id), $0) }
            for i in installs {
                context.begin("Local staging · copying folder #\(i + 1)", roots[i].deletingLastPathComponent())
                try check()
                report("Downloading " + roots[i].lastPathComponent)
                try copy(sources[i], to: stages[i])
                if syntheticModes { try restoreModes(stages[i], key(roots[i]), snapshot.files) }
                try checkpoint("downloaded")
            }
            downloaded = snapshot.files.values.filter { $0.hash != nil }.count
        } else {
            for i in installs {
                context.begin("Local staging · copying folder #\(i + 1)", roots[i].deletingLastPathComponent())
                try check()
                guard let entries = part(snapshot.files, roots[i]), entries[""]?.hash == nil else {
                    throw Failure("Invalid root in manifest")
                }
                try prepareDirectory(stages[i])
                for (relative, entry) in entries where entry.hash == nil && !relative.isEmpty {
                    let child = try checkedPath(String(relative.dropFirst()), below: stages[i])
                    try fm.createDirectory(at: child, withIntermediateDirectories: true)
                }
                for (relative, entry) in entries {
                    guard entry.hash != nil else { continue }
                    let path = key(roots[i]) + relative
                    let child = try checkedPath(String(relative.dropFirst()), below: stages[i])
                    if let match = localMatch(path, entry) {
                        try copy(localURL(match), to: child, local: true)
                        reused += 1
                    } else {
                        try copy(source(snapshot, path: path), to: child)
                        downloaded += 1
                    }
                }
                try restoreModes(stages[i], key(roots[i]), snapshot.files)
                try checkpoint("downloaded")
            }
        }
        // Untouched roots are verified by the active-tree scan below. Avoid
        // reading a large, unchanged media collection twice in succession.
        meter?.begin("Verifying incoming checksums", tree: installedFiles)
        for i in installs {
            guard try scan(stages[i], meter: meter) == part(snapshot.files, roots[i]) else {
                throw Failure("Download verification failed")
            }
        }
        meter?.begin("Checking for local edits", tree: original)
        guard try combined(roots) == original, try head.read() as UUID? == current,
              try config.read() as UUID == repository else { throw conflict() }
        try check()
        try cloud?.checkTip()
        try control?.poll(final: true)
        try volumeCheck()
        // Staged data and later the swaps must survive a power loss before the
        // journal or local state describes them.
        func settleInstalled() throws {
            for i in installs {
                context.begin("Flushing local folder #\(i + 1)", roots[i].deletingLastPathComponent())
                try settle(roots[i].deletingLastPathComponent())
            }
        }
        try settleInstalled()
        try writeJournal(pending)
        meter?.begin("Installing folders and retaining backups")
        journalStarted = true
        for i in installs {
            context.begin("Installing local folder #\(i + 1)", roots[i].deletingLastPathComponent())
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
        meter?.begin("Verifying installed checksums", tree: snapshot.files)
        guard try combined(roots) == snapshot.files else { throw Failure("Installation verification failed", 6) }
        try settleInstalled()
        device.base = current
        device.files = published?.files
        context.begin("Saving local state", state)
        try checkpoint("beforeState")
        try commit(pending)
        try checkpoint("afterState")
        try fm.removeItem(at: journal)
        let result = "Installed \(id.uuidString) · \(downloaded) downloaded · \(reused) reused"
        if current == id {
            finish(snapshot, result)
        } else {
            if let published = published { try? confirm(published, matches: published.files == snapshot.files) }
            report(result)
        }
    }
}
