import Foundation
import CryptoKit

// Use configured remotes only. No shell, connection strings or inline credentials.
struct RcloneRunner {
    var config: URL?
    var workingDirectory: URL?

    func run(_ arguments: [String]) throws -> Data {
        guard !Thread.isMainThread else { throw Failure("Run rclone in the background.") }
        guard let binary = ["/opt/homebrew/bin/rclone", "/usr/local/bin/rclone"].first(where: fm.isExecutableFile(atPath:))
        else { throw Failure("Install rclone with Homebrew or in /usr/local/bin.") }
        let process = Process(), pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: binary)
        process.currentDirectoryURL = workingDirectory
        process.environment = ["HOME": fm.homeDirectoryForCurrentUser.path,
                               "PATH": "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin"]
        process.arguments = ["--ask-password=false", "--contimeout", "15s", "--timeout", "60s",
                             "--retries", "1", "--low-level-retries", "2"] +
            (config.map { ["--config", $0.path] } ?? []) + arguments
        process.standardInput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        process.standardOutput = pipe
        try process.run()
        let timeout = DispatchWorkItem { if process.isRunning { process.terminate() } }
        DispatchQueue.global().asyncAfter(deadline: .now() + 180, execute: timeout)
        defer { timeout.cancel() }
        let result = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            throw Failure("rclone failed (exit " + String(process.terminationStatus) + "). Check network, config and permissions.")
        }
        return result
    }

    func remotes() throws -> [String] {
        let output = String(decoding: try run(["listremotes"]), as: UTF8.self)
        return output.split(whereSeparator: { $0.isNewline }).compactMap {
            let name = String($0.dropLast())
            return $0.last == ":" && RcloneStore.validRemote(name) ? name : nil
        }
    }
}

final class RcloneStore: ObjectStore {
    let runner: RcloneRunner
    let path: String
    private var records = [String: String]()

    static func validRemote(_ name: String) -> Bool {
        !name.isEmpty && !name.hasPrefix("-") && name.unicodeScalars.allSatisfy {
            CharacterSet.alphanumerics.union(CharacterSet(charactersIn: " _.-")).contains($0)
        }
    }

    init(remote: String, root: String, runner: RcloneRunner) throws {
        guard Self.validRemote(remote), validKey(root), root.hasPrefix("s_"),
              try runner.remotes().contains(remote) else { throw Failure("Select a configured rclone remote.") }
        self.runner = runner
        path = remote + ":RB-Sync/" + root + "/"
    }

    func allocate() -> String { "b_" + UUID().uuidString }
    func slotKey() -> String { "s_" + UUID().uuidString }

    // Only list the small publication records, never the media blocks.
    func refresh() throws {
        struct Item: Decodable { let Name: String }
        let data = try runner.run(["lsjson", path + "versions", "--files-only", "--no-modtime", "--no-mimetype"])
        var next = [String: String]()
        for item in try JSONDecoder().decode([Item].self, from: data) {
            let parts = item.Name.components(separatedBy: ".")
            guard parts.count == 3, parts[2] == "bin", parts[0].hasPrefix("s_"),
                  validKey(parts[0]), parts[1].count == 64, parts[1].allSatisfy({ $0.isHexDigit }) else { continue }
            guard next.updateValue(item.Name, forKey: parts[0]) == nil else {
                throw Failure("Competing rclone versions. Both retained. Stop syncing and review the repository.", 4)
            }
        }
        for (key, name) in records where next[key] != name {
            throw Failure("The rclone history changed. Retry after storage has settled.")
        }
        records = next
    }

    private func digest(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    func validateCachedSlot(_ key: String, data: Data) throws {
        guard records[key] == key + "." + digest(data) + ".bin" else {
            throw Failure("Missing or changed rclone version. Check the original remote.")
        }
    }

    func read(_ key: String) throws -> Data? {
        guard validKey(key) else { throw Failure("Invalid rclone object key.") }
        let file: String
        if key.hasPrefix("s_") {
            guard let name = records[key] else { return nil }
            file = "versions/" + name
        } else {
            guard key.hasPrefix("b_") else { throw Failure("Unknown rclone object.") }
            file = "objects/" + key + ".bin"
        }
        let data = try runner.run(["cat", path + file, "--count", "5242881"])
        guard data.count <= 5242880 else { throw Failure("Oversized rclone object.") }
        if key.hasPrefix("s_") { try validateCachedSlot(key, data: data) }
        return data
    }

    func create(_ key: String, data: Data) throws {
        guard validKey(key), records[key] == nil else { throw Failure("rclone version already claimed.", 4) }
        let slot = key.hasPrefix("s_")
        guard slot || key.hasPrefix("b_") else { throw Failure("Invalid object name.") }
        let file = slot ? "versions/" + key + "." + digest(data) + ".bin" : "objects/" + key + ".bin"
        let temp = fm.temporaryDirectory.child(UUID().uuidString)
        try fm.createDirectory(at: temp, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: temp) }
        let source = temp.child("data")
        try data.write(to: source)
        _ = try runner.run(["copyto", source.path, path + file, "--immutable"])
        if slot { try refresh() }
    }
}

public struct RcloneAccount: Codable, StorageProvider {
    public enum Backend: String, CaseIterable {
        case existing = "Existing remote"
        case onedrive = "OneDrive"
        case drive = "Google Drive"
        case dropbox = "Dropbox"
        case box = "Box"
        case alias = "Local test folder"

        var identifier: String {
            switch self {
            case .existing: return ""
            case .onedrive: return "onedrive"
            case .drive: return "drive"
            case .dropbox: return "dropbox"
            case .box: return "box"
            case .alias: return "alias"
            }
        }
    }

    private(set) var managedID: UUID? = nil
    private static var settings: URL {
        fm.homeDirectoryForCurrentUser.child("Library/Application Support/RBSync/Remotes")
    }

    public static func configure(_ backend: Backend, name: String, code: String, folder: URL?) throws -> Self {
        if backend == .existing { return try connect(name, code: code) }
        return try configure(backend, name: name, code: code, folder: folder, settings: settings)
    }

    static func configure(_ backend: Backend, name: String, code: String, folder: URL?, settings: URL) throws -> Self {
        guard backend != .existing, RcloneStore.validRemote(name), name.count <= 64,
              name.trimmingCharacters(in: .whitespacesAndNewlines) == name,
              name != ".", name != ".." else { throw Failure("Use a short remote name without special characters.") }
        guard code.isEmpty || (code.hasPrefix("s_") && validKey(code)) else { throw Failure("Check the pairing code.") }
        var arguments = ["config", "create", name, backend.identifier, "--no-output"]
        if backend == .alias {
            guard let folder = folder, try folder.exists(),
                  try folder.resourceValues(forKeys: [.isDirectoryKey, .volumeIsLocalKey]).isDirectory == true,
                  try folder.resourceValues(forKeys: [.volumeIsLocalKey]).volumeIsLocal == true,
                  !folder.path.contains("\n"), !folder.path.contains("\r") else {
                throw Failure("Choose a local test folder.")
            }
            arguments += ["remote", folder.path]
        }
        let id = UUID()
        let directory = settings.child(id.uuidString)
        try fm.createDirectory(at: settings, withIntermediateDirectories: true)
        try fm.createDirectory(at: directory, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        var keep = false
        defer { if !keep { try? fm.removeItem(at: directory) } }
        let file = directory.child("rclone.conf")
        let runner = RcloneRunner(config: file)
        _ = try runner.run(arguments)
        try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        var account = try connect(name, code: code, runner: runner)
        account.managedID = id
        keep = true
        return account
    }

    func configuration(in settings: URL) -> URL? {
        managedID.map { settings.child($0.uuidString).child("rclone.conf") }
    }

    // Only delete the private configuration this app created. Never modify
    // the default rclone config or remove anything from remote storage.
    public func forget() {
        guard let file = configuration(in: Self.settings) else { return }
        try? fm.removeItem(at: file)
        _ = rmdir(file.deletingLastPathComponent().path)
    }


    public let remote: String
    public let root: String
    public var directory: String { "Rclone-" + SHA256.hash(data: Data(root.utf8)).map { String(format: "%02x", $0) }.joined() }
    public static func remotes() throws -> [String] { try RcloneRunner().remotes() }

    public static func connect(_ remote: String, code: String) throws -> Self {
        try connect(remote, code: code, runner: RcloneRunner())
    }

    static func connect(_ remote: String, code: String, runner: RcloneRunner) throws -> Self {
        let root = code.isEmpty ? "s_" + UUID().uuidString : code
        let store = try RcloneStore(remote: remote, root: root, runner: runner)
        if code.isEmpty { _ = try CloudStorage.initialize(store, root: root) }
        else { try store.refresh() }
        guard try CloudStorage.validRoot(store, root) else { throw Failure("Check remote and pairing code.") }
        return Self(remote: remote, root: root)
    }

    public func execute(_ engine: Sync, _ arguments: [String]) throws {
        try execute(engine, arguments, runner: RcloneRunner(config: configuration(in: Self.settings)))
    }

    func execute(_ engine: Sync, _ arguments: [String], runner: RcloneRunner) throws {
        guard arguments != ["automatic"] else { throw Failure("Publish manually, one Mac at a time.") }
        let store = try RcloneStore(remote: remote, root: root, runner: runner)
        try CloudStorage(store: store, root: root).execute(engine, arguments)
    }
}
