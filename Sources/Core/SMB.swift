import Foundation
import NetFS

public struct SMBShare: Codable, Equatable {
    let server: URL
    let components: [String]
    public let identity: UUID?

    static func endpoint(_ url: URL) -> URL? {
        guard var parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
              parts.scheme?.lowercased() == "smb", let host = parts.host, !host.isEmpty,
              url.pathComponents.count == 2 else { return nil }
        parts.user = nil
        parts.password = nil
        parts.query = nil
        parts.fragment = nil
        parts.host = host.lowercased()
        parts.path = "/" + url.lastPathComponent
        return parts.url
    }

    static func remote(_ volume: URL) -> URL? {
        guard let url = try? volume.resourceValues(forKeys: [.volumeURLForRemountingKey]).volumeURLForRemounting
        else { return nil }
        return endpoint(url)
    }

    public static func capture(_ folder: URL) -> SMBShare? {
        let path = folder.resolvingSymlinksInPath()
        guard let volume = try? path.resourceValues(forKeys: [.volumeURLKey]).volume,
              let server = remote(volume), path.pathComponents.starts(with: volume.pathComponents)
        else { return nil }
        let relative = Array(path.pathComponents.dropFirst(volume.pathComponents.count))
        let id: UUID? = try? path.child("repository.json").read()
        return SMBShare(server: server, components: relative, identity: id)
    }

    func resolve(volumes: [URL], endpoint: (URL) -> URL?) throws -> URL? {
        guard Self.endpoint(server) == server,
              components.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." && !$0.contains("/") })
        else { throw Failure("Invalid SMB settings. Select the share again.") }
        for volume in volumes where endpoint(volume) == server {
            var url = volume
            for part in components {
                url = url.child(part)
                guard try url.exists() else { throw Failure("Repository folder missing. Check the NAS.") }
            }
            if let identity = identity {
                let config = url.child("repository.json")
                guard try config.exists(), try config.read() as UUID == identity
                else { throw Failure("Different repository. Check the NAS.") }
            }
            return url
        }
        return nil
    }

    public func connect(interactive: Bool, mount: Bool = true) throws -> URL? {
        func mounted() throws -> URL? {
            let volumes = fm.mountedVolumeURLs(includingResourceValuesForKeys: nil, options: []) ?? []
            return try resolve(volumes: volumes, endpoint: Self.remote)
        }
        return try reconnect(mount: mount, lookup: mounted) {
            // NetAuth handles saved Keychain credentials. Only explicit sign-in may prompt.
            let options = NSMutableDictionary(dictionary: ["UIOption": interactive ? "AllowUI" : "NoUI"])
            _ = NetFSMountURLSync(server as CFURL, nil, nil, nil, options, nil, nil)
        }
    }

    func reconnect(mount: Bool, lookup: () throws -> URL?, request: () -> Void) throws -> URL? {
        do {
            if let url = try lookup() { return url }
            guard mount else { return nil }
            request()
            return try lookup()
        } catch {
            // Only transport errors may offer offline launch. Invalid identity,
            // permissions and corrupt metadata must remain hard failures.
            var cause: NSError? = error as NSError
            while let current = cause {
                if current.domain == NSPOSIXErrorDomain,
                   [ENETDOWN, ENETUNREACH, EHOSTDOWN, EHOSTUNREACH, ENOTCONN, ETIMEDOUT,
                    ECONNRESET, ECONNABORTED].contains(Int32(current.code)) { return nil }
                cause = current.userInfo[NSUnderlyingErrorKey] as? NSError
            }
            throw error
        }
    }
}

extension Sync {
    public func checkOffline(repository: UUID) throws {
        let lock = open(state.child("lock").path, O_RDWR | O_NOFOLLOW)
        guard lock >= 0 else { throw Failure("Sync online first.") }
        defer { close(lock) }
        guard flock(lock, LOCK_EX | LOCK_NB) == 0,
              !(try state.child("pending.json").exists()) else {
            throw Failure("Sync or recovery pending. Reconnect before launching.")
        }
        let device: State = try state.child("state.json").read()
        let cache: QuickCache = try state.child("quick-v1.json").read()
        let roots = media + [traktor3, traktor4].compactMap { $0 } + [local]
        guard device.repository == repository, device.base == cache.snapshot,
              cache.repository == repository, cache.roots == roots.map({ $0.path }),
              let files = device.files.map(withoutFinderMetadata) else { throw Failure("Check this setup online first.") }
        for root in roots {
            guard try root.exists(), try root.resourceValues(forKeys: [.volumeIsLocalKey]).volumeIsLocal == true,
                  try root.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true
            else { throw Failure("A local folder is unavailable.") }
        }
        // Walk from trusted local roots. Never turn paths from state into file URLs.
        var remaining = Set(files.keys)
        func visit(_ url: URL, _ key: String) throws {
            var info = stat()
            guard lstat(url.path, &info) == 0 else { throw Failure("Cannot inspect local setup.") }
            let kind = info.st_mode & S_IFMT
            guard kind == S_IFREG || kind == S_IFDIR else { throw Failure("Unsupported local file.") }
            if let entry = files[key] {
                guard (entry.hash == nil) == (kind == S_IFDIR) else { throw Failure("Local file type changed.") }
                remaining.remove(key)
            }
            if kind == S_IFDIR {
                for name in try fm.contentsOfDirectory(atPath: url.path) where !isFinderMetadata(name) {
                    try visit(url.child(name), key + "/" + name)
                }
            }
        }
        try visit(local, "")
        for folder in media { try visit(folder, "media/" + folder.lastPathComponent) }
        if let folder = traktor3 { try visit(folder, "traktor3") }
        if let folder = traktor4 { try visit(folder, "traktor4") }
        guard remaining.isEmpty else { throw Failure("Missing local files. Reconnect before opening.") }
        try check()
    }
}
