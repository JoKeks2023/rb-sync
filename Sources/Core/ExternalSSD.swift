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
        try transfer(engine, arguments, folder: location.folder)
    }

    func transfer(_ engine: Sync, _ arguments: [String], folder: URL) throws {
        guard arguments != ["init"], try folder.child("repository.json").read() as UUID == repository else {
            throw Failure("Incorrect SSD repository.")
        }
        var sync = engine
        sync.repo = folder
        sync.directSSD = true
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
