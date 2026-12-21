import Foundation

public struct ExternalSSD: Codable, StorageProvider {
    let volume: UUID
    let path: [String]
    public let repository: UUID
    public var directory: String { "SSD-" + volume.uuidString + "-" + repository.uuidString }

    static func identifier(_ url: URL) -> UUID? {
        guard let values = try? url.resourceValues(forKeys: [.volumeIsLocalKey, .volumeIsInternalKey,
            .volumeUUIDStringKey, .volumeIsReadOnlyKey]), values.volumeIsLocal == true,
            values.volumeIsInternal == false, values.volumeIsReadOnly == false,
            let id = values.volumeUUIDString else { return nil }
        return UUID(uuidString: id)
    }

    private static func selection(_ folder: URL) throws -> (UUID, [String]) {
        let url = folder.standardizedFileURL.resolvingSymlinksInPath()
        guard let volume = try url.resourceValues(forKeys: [.volumeURLKey]).volume,
              let id = identifier(volume), url.pathComponents.starts(with: volume.pathComponents),
              url.pathComponents.count > volume.pathComponents.count else {
            throw Failure("Choose a folder on a writable external disk with a volume UUID. APFS recommended.")
        }
        return (id, Array(url.pathComponents.dropFirst(volume.pathComponents.count)))
    }

    public static func select(_ folder: URL, initialize: Bool) throws -> Self {
        let (id, parts) = try selection(folder)
        let url = folder.standardizedFileURL.resolvingSymlinksInPath()
        if initialize {
            // The init command requires an empty directory and never touches local DJ data.
            try Sync.initializeRepository(url, identifier: UUID())
        }
        let config = url.child("repository.json")
        guard try config.exists(), try url.child("HEAD.json").exists(), try url.child("snapshots").exists() else {
            throw Failure("Select the original RB Sync folder or create a new empty folder.")
        }
        let device = Self(volume: id, path: parts, repository: try config.read())
        _ = try device.location()
        return device
    }

    func resolve(_ volumes: [URL], identify: (URL) -> UUID?) throws -> (disk: URL, folder: URL) {
        let matches = volumes.filter { identify($0) == volume }
        if matches.isEmpty { throw Failure("Connect the original writable SSD.", 8) }
        guard matches.count == 1, let disk = matches.first, !path.isEmpty else {
            throw Failure("Connect the original writable SSD. Its volume ID must be unique.")
        }
        var folder = disk
        for part in path {
            guard !part.isEmpty, part != ".", part != "..", !part.contains("/") else { throw Failure("Invalid SSD path.") }
            folder = folder.child(part)
            guard try folder.exists() else { throw Failure("SSD repository folder missing.") }
        }
        let config = folder.child("repository.json")
        guard identify(folder) == volume, try config.exists(), try config.read() as UUID == repository else {
            throw Failure("SSD repository identity changed. Check the selected folder.")
        }
        return (disk, folder)
    }

    public func location() throws -> (disk: URL, folder: URL) {
        let volumes = fm.mountedVolumeURLs(includingResourceValuesForKeys: nil, options: []) ?? []
        return try resolve(volumes, identify: Self.identifier)
    }

    public func latest() throws -> UUID {
        let head: UUID? = try location().folder.child("HEAD.json").read()
        guard let head = head else { throw Failure("Publish the first version from the source Mac.") }
        return head
    }

    public func execute(_ engine: Sync, _ arguments: [String]) throws {
        let location = try location()
        var guarded = engine
        guarded.volumeCheck = {
            guard Self.identifier(URL(fileURLWithPath: location.folder.path)) == volume else {
                throw Failure("SSD changed or disconnected. Reconnect the original disk.", 8)
            }
        }
        try transfer(guarded, arguments, folder: location.folder)
    }

    func transfer(_ engine: Sync, _ arguments: [String], folder: URL) throws {
        guard arguments != ["init"], try folder.child("repository.json").read() as UUID == repository else {
            throw Failure("Incorrect SSD repository.")
        }
        var sync = engine
        sync.repo = folder
        sync.directSSD = true
        sync.ssdVolume = volume
        let checkVolume = engine.volumeCheck
        sync.volumeCheck = {
            try checkVolume()
            let config = folder.child("repository.json")
            guard try config.exists(), try config.read() as UUID == repository else {
                throw Failure("SSD repository changed. Reconnect the original disk.", 8)
            }
        }
        if arguments == ["onMount"], Self.interrupted(engine.state) {
            guard !Self.manuallyStopped(engine.state) else { throw Failure("Transfer stopped. Use Resume.") }
            return try sync.execute(["resumeSSD"])
        }
        if arguments == ["onMount"] {
            guard try engine.state.child("state.json").exists(),
                  !(try engine.state.child("pending.json").exists()) else {
                throw Failure("Sync manually before enabling sync on connect.")
            }
            let state: State = try engine.state.child("state.json").read()
            guard state.base != nil, state.repository == repository else { throw Failure("Sync manually first.") }
            try sync.execute(["sync"])
        } else {
            try sync.execute(arguments)
        }
    }
}

extension ExternalSSD {
    public static func interrupted(_ state: URL) -> Bool {
        fm.fileExists(atPath: state.child("ssd-transfer.json").path)
    }
}

struct SSDJob: Codable, Equatable {
    let volume, repository, token, snapshot: UUID
    let head, base: UUID?
    let paths, command: [String]
    let before: String?
    let after: String
}

// The length of a partial file is only a hint. Compare every existing block
// to the source before trusting it, including the last, possibly torn write.
final class SSDCopy {
    private let size = 1024 * 1024
    private let input, prior: UnsafeMutableRawPointer
    var monitor: (Int) throws -> Void = { _ in }
    var nextFile: () -> Void = {}
    let resume: Bool
    init(resume: Bool) {
        self.resume = resume
        input = .allocate(byteCount: size, alignment: 16)
        prior = .allocate(byteCount: size, alignment: 16)
    }
    deinit { input.deallocate(); prior.deallocate() }

    func directory(_ url: URL) throws {
        if resume, try url.exists() {
            var info = stat()
            guard lstat(url.path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR else {
                throw Failure("Invalid SSD staging directory.")
            }
        } else { try url.make() }
    }

    func remaining(_ cost: UInt64, at url: URL) throws -> UInt64 {
        guard resume, try url.exists() else { return cost }
        var info = stat()
        guard lstat(url.path, &info) == 0 else { throw error() }
        if info.st_mode & S_IFMT == S_IFDIR {
            var left = cost
            for name in try fm.contentsOfDirectory(atPath: url.path) {
                try monitor(0)
                left = try remaining(left, at: url.child(name))
            }
            return left
        }
        let allocated = UInt64(info.st_blocks) * 512
        return cost - min(cost, allocated)
    }

    private func error() -> NSError { NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }

    func copy(_ source: URL, to target: URL, meter: TransferMeter?, checkpoint: (String) throws -> Void) throws {
        try monitor(0)
        var info = stat()
        guard lstat(source.path, &info) == 0 else { throw error() }
        if info.st_mode & S_IFMT == S_IFDIR {
            try directory(target)
            for name in try fm.contentsOfDirectory(atPath: source.path) {
                try autoreleasepool {
                    try copy(source.child(name), to: target.child(name), meter: meter, checkpoint: checkpoint)
                }
            }
            guard copyfile(source.path, target.path, nil, copyfile_flags_t(COPYFILE_METADATA | COPYFILE_NOFOLLOW)) == 0 else { throw error() }
            return
        }
        guard info.st_mode & S_IFMT == S_IFREG else { throw Failure("Unsupported SSD source.") }
        nextFile()
        let src = open(source.path, O_RDONLY | O_NOFOLLOW)
        guard src >= 0 else { throw error() }
        defer { close(src) }
        let existing = try resume && target.exists()
        let dst = open(target.path, O_RDWR | O_NOFOLLOW | O_NONBLOCK | (existing ? 0 : O_CREAT | O_EXCL), 0o600)
        guard dst >= 0 else { throw error() }
        defer { close(dst) }
        var partial = stat()
        guard fstat(dst, &partial) == 0, partial.st_mode & S_IFMT == S_IFREG,
              partial.st_nlink == 1, partial.st_size <= info.st_size,
              partial.st_dev != info.st_dev || partial.st_ino != info.st_ino else {
            throw Failure("Unsafe SSD partial file. Check the destination.")
        }
        var offset: off_t = 0
        while offset < info.st_size {
            try monitor(size)
            let count = min(size, Int(info.st_size - offset))
            func transferBytes(_ fd: Int32, _ buffer: UnsafeMutableRawPointer, write: Bool = false) throws {
                var done = 0
                while done < count {
                    let pos = offset + off_t(done)
                    let n = write ? pwrite(fd, buffer + done, count - done, pos) : pread(fd, buffer + done, count - done, pos)
                    if n < 0 && errno == EINTR { continue }
                    if n < 0 { throw error() }
                    guard n > 0 else { throw Failure("SSD transfer interrupted.") }
                    done += n
                }
            }
            try transferBytes(src, input)
            let complete = offset + off_t(count) <= partial.st_size
            if complete { try transferBytes(dst, prior) }
            if complete && memcmp(input, prior, count) == 0 {
                try checkpoint("ssdBlockReused")
            } else {
                try transferBytes(dst, input, write: true)
                try checkpoint("ssdBlockWritten")
            }
            offset += off_t(count)
            meter?.add(UInt64(count))
        }
        guard fcopyfile(src, dst, nil, copyfile_flags_t(COPYFILE_METADATA)) == 0 else { throw error() }
        meter?.file()
    }
}

// A stop is cooperative. Never interrupt the journal, directory swaps or recovery.
public final class TransferControl {
    private let gate = NSCondition()
    private var paused = false, stopped = false, sealed = false
    public init() {}

    public var canInterrupt: Bool {
        gate.lock()
        defer { gate.unlock() }
        return !sealed && !stopped
    }

    @discardableResult public func request(pause: Bool, stop: Bool = false) -> Bool {
        gate.lock()
        defer { gate.unlock() }
        guard !sealed, !stopped else { return false }
        paused = pause
        stopped = stop
        gate.broadcast()
        return true
    }

    func poll(final: Bool = false) throws {
        gate.lock()
        defer { gate.unlock() }
        while paused && !stopped { gate.wait() }
        if stopped { throw Failure("Stopped safely. Use Resume if a copy is pending.", 9) }
        if final { sealed = true }
    }
}

extension ExternalSSD {
    public static func manuallyStopped(_ state: URL) -> Bool {
        let marker = state.child("ssd-stop.json")
        guard fm.fileExists(atPath: marker.path) else { return false }
        guard let token: UUID = try? marker.read(),
              let job: SSDJob = try? state.child("ssd-transfer.json").read() else { return true }
        return token == job.token
    }

    static func validateNames(_ files: Tree) throws {
        let invalid = CharacterSet(charactersIn: "\"*/:<>?\\|").union(.controlCharacters)
        var seen = Set<String>()
        for key in files.keys {
            let name = key.split(separator: "/").last.map(String.init) ?? ""
            if !name.isEmpty {
                guard name.utf16.count <= 255, !name.hasSuffix(" "), !name.hasSuffix("."),
                      name.rangeOfCharacter(from: invalid) == nil else {
                    throw Failure("Incompatible exFAT name: " + name + ". Check the source or use APFS.")
                }
            }
            guard seen.insert(key.precomposedStringWithCanonicalMapping.uppercased()).inserted else {
                throw Failure("Two paths would collide on exFAT. Check spelling and case or use a case-sensitive destination.")
            }
        }
    }

    // Staging from a different Mac may still be active. Report only, never delete.
    static func otherPartials(_ folder: URL, excluding active: UUID?) throws -> Int {
        let prefix = ".RB-Partial-"
        var count = 0
        for name in try fm.contentsOfDirectory(atPath: folder.path) where name.hasPrefix(prefix) {
            guard let id = UUID(uuidString: String(name.dropFirst(prefix.count))), id != active else { continue }
            var info = stat()
            if lstat(folder.child(name).path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR { count += 1 }
        }
        return count
    }
}
