import Foundation
import CryptoKit
import Darwin

// Read-only check of the locations a DJ database points to. A matching tree
// proves that files were transferred, not that the database can find them.
// Nothing here opens the encrypted rekordbox database or changes a reference.
public enum TrackState: String, CaseIterable {
    case found, missing, otherPath, volumeOffline, unreadable, onlineOnly, unsupported

    public var title: String {
        switch self {
        case .found: return "Found"
        case .missing: return "Missing file"
        case .otherPath: return "Different path on this Mac"
        case .volumeOffline: return "Volume not connected"
        case .unreadable: return "Not readable"
        case .onlineOnly: return "Not downloaded (cloud only)"
        case .unsupported: return "Cannot be checked"
        }
    }

    public var advice: String {
        switch self {
        case .found: return ""
        case .missing: return "Add the folder to the synced media or relocate the track in the DJ app."
        case .otherPath: return "The database expects another absolute path. Use identical folder paths on both Macs or relocate the tracks in the DJ app."
        case .volumeOffline: return "Connect the volume with exactly this name, then check again."
        case .unreadable: return "Check file permissions and Files and Folders access in Privacy & Security."
        case .onlineOnly: return "Download the files in Finder before going offline."
        case .unsupported: return "Streaming tracks and relative references have no local file path."
        }
    }

    public var isProblem: Bool { self != .found && self != .unsupported }
}

public struct TrackExample: Hashable {
    public let path: String
    // Same relative path below a synced folder. Contents are not compared.
    public let candidate: String?
}

public struct TrackReport {
    public enum Verdict { case verified, partial, problems, unverified }
    public static let exampleLimit = 25

    public let app: String
    public internal(set) var sources = [String]()
    public internal(set) var notes = [String]()
    public internal(set) var counts = [TrackState: Int]()
    public internal(set) var examples = [TrackState: [TrackExample]]()
    public internal(set) var outside = 0
    var authoritative = false
    private var mark = [UInt8](repeating: 0, count: 32)

    init(app: String) { self.app = app }

    public var total: Int { counts.values.reduce(0, +) }
    public var problems: Int { counts.filter { $0.key.isProblem }.values.reduce(0, +) }
    public var verdict: Verdict {
        if total == 0 { return .unverified }
        if problems > 0 { return .problems }
        if counts[.found, default: 0] == 0 { return .unverified }
        return authoritative && notes.isEmpty && counts[.unsupported, default: 0] == 0 ? .verified : .partial
    }

    // Identifies the exact set of problems without keeping or exposing paths.
    public var problemDigest: String { app + ":" + Data(mark).base64EncodedString() }

    mutating func add(_ state: TrackState, _ path: String, candidate: String? = nil) {
        counts[state, default: 0] += 1
        guard state != .found else { return }
        if state.isProblem {
            for (i, byte) in SHA256.hash(data: Data((state.rawValue + "\0" + path).utf8)).enumerated() { mark[i] ^= byte }
        }
        if examples[state, default: []].count < Self.exampleLimit {
            examples[state, default: []].append(TrackExample(path: path, candidate: candidate))
        }
    }

    // Counts only. Safe for status messages and diagnostics.
    public var summary: String {
        switch verdict {
        case .unverified: return "Music paths not verified" + (notes.first.map { " · " + $0 } ?? "")
        case .verified: return "Music paths checked · \(total) found"
        case .partial:
            var text = "Music paths partly checked · \(counts[.found, default: 0]) of \(total) found"
            if let note = notes.first { text += " · " + note }
            return text
        case .problems:
            let parts = TrackState.allCases.filter { $0.isProblem && counts[$0, default: 0] > 0 }
                .map { "\(counts[$0]!) " + $0.title.prefix(1).lowercased() + $0.title.dropFirst() }
            return "Music paths · \(problems) of \(total) need attention · " + parts.joined(separator: ", ")
        }
    }
}

public struct TrackCheck {
    public var library: URL?
    public var traktor: URL?
    public var export: URL?
    public var synced: [URL]
    public let app: String

    var home = fm.homeDirectoryForCurrentUser.path
    var volumes = "/Volumes"
    var startupDisk: String? = (try? URL(fileURLWithPath: "/").resourceValues(forKeys: [.volumeNameKey]))?.volumeName
    // An empty leftover folder below /Volumes is not a mounted disk.
    var mounted: (String) -> Bool = { path in
        var disk = stat(), parent = stat(), link = stat()
        guard lstat(path, &link) == 0, stat(path, &disk) == 0,
              stat((path as NSString).deletingLastPathComponent, &parent) == 0 else { return false }
        return link.st_mode & S_IFMT == S_IFLNK || disk.st_dev != parent.st_dev
    }

    public static func rekordbox(library: URL, export: URL?, synced: [URL]) -> TrackCheck {
        TrackCheck(library: library, traktor: nil, export: export, synced: synced + [library], app: "rekordbox")
    }

    public static func traktor(_ root: URL, title: String, synced: [URL]) -> TrackCheck {
        TrackCheck(library: nil, traktor: root, export: nil, synced: synced + [root], app: title)
    }

    // An export at the top of a synced folder travels with the setup.
    public static func discoverExport(in folders: [URL]) -> URL? {
        folders.map { $0.child("rekordbox.xml") }.first { url in
            var info = stat()
            return lstat(url.path, &info) == 0 && info.st_mode & S_IFMT == S_IFREG
        }
    }

    // A dead network mount can block a stat call indefinitely. Give up without
    // claiming a result. The abandoned worker ends when the call returns.
    public func run(timeout: TimeInterval = 120) -> TrackReport {
        let done = DispatchSemaphore(value: 0)
        let cancelled = Flag(), box = Box()
        DispatchQueue.global(qos: .userInitiated).async {
            box.report = evaluate(cancelled)
            done.signal()
        }
        if done.wait(timeout: .now() + timeout) == .success, let report = box.report { return report }
        cancelled.set()
        var report = TrackReport(app: app)
        report.notes = ["Check timed out. A volume may not be responding."]
        return report
    }

    private final class Box: @unchecked Sendable { var report: TrackReport? }
    private final class Flag: @unchecked Sendable {
        private let lock = NSLock()
        private var value = false
        func set() { lock.lock(); value = true; lock.unlock() }
        var isSet: Bool { lock.lock(); defer { lock.unlock() }; return value }
    }

    private func evaluate(_ cancelled: Flag) -> TrackReport {
        var report = TrackReport(app: app)
        var disks = [String: Bool]()
        func judge(_ location: TrackLocation) {
            switch location {
            case .none(let raw): report.add(.unsupported, raw)
            case .file(let path, let otherDisk): inspect(path, otherDisk: otherDisk, &report, &disks)
            }
        }
        if let root = traktor {
            let file = root.child("collection.nml")
            do {
                let parser = CollectionParser(.traktor, volumes: volumes, startupDisk: startupDisk,
                                              cancelled: { cancelled.isSet }, found: judge)
                try parser.read(file)
                report.sources = ["Traktor collection" + Self.date(file)]
                report.authoritative = true
                if let note = parser.countNote { report.notes.append(note) }
            } catch {
                // Never present results from a partially parsed collection.
                report = TrackReport(app: app)
                report.notes = [(error as? Failure)?.message ?? "Cannot read collection.nml."]
            }
            return report
        }
        guard let library = library else { return report }
        var seen = Set<String>()
        var current = false
        if let export = export {
            var locations = [TrackLocation]()
            do {
                let parser = CollectionParser(.rekordbox, volumes: volumes, startupDisk: startupDisk,
                                              cancelled: { cancelled.isSet }, found: { locations.append($0) })
                try parser.read(export)
                let database = Self.databaseDate(library)
                let exported = Self.modified(export)
                current = exported != nil && database != nil && exported! >= database!
                report.sources.append("rekordbox XML export" + Self.date(export))
                if !current { report.notes.append("Library changed after the XML export") }
                if let note = parser.countNote { report.notes.append(note) }
                for location in locations {
                    if case .file(let path, _) = location { seen.insert(path) }
                    judge(location)
                }
                report.authoritative = true
            } catch {
                report.notes.append((error as? Failure)?.message ?? "Cannot read the XML export.")
            }
        }
        if !current {
            // Analysis files are found automatically but can outlive a deleted or
            // relocated track. They never count as a complete source.
            var readable = 0, opaque = 0
            AnalysisFiles.visit(library, cancelled: { cancelled.isSet }) { path in
                guard let path = path, path.hasPrefix("/") else { opaque += 1; return }
                readable += 1
                if seen.insert(path).inserted { judge(.file(path, otherDisk: false)) }
            }
            if readable > 0 { report.sources.append("rekordbox analysis files (\(readable))") }
            if !report.authoritative {
                if readable == 0 { report.notes.insert("Select a current rekordbox XML export", at: 0) }
                else { report.notes.insert("Based on analysis files only", at: 0) }
            }
            if opaque > 0 { report.notes.append("\(opaque) analysis files without an absolute path") }
        }
        return report
    }

    private func inspect(_ path: String, otherDisk: Bool, _ report: inout TrackReport, _ disks: inout [String: Bool]) {
        var info = stat()
        if stat(path, &info) == 0 {
            guard info.st_mode & S_IFMT == S_IFREG else { report.add(.missing, path); return }
            if otherDisk { report.add(.otherPath, path, candidate: path); return }
            if info.st_flags & UInt32(SF_DATALESS) != 0 { report.add(.onlineOnly, path); return }
            guard access(path, R_OK) == 0 else { report.add(.unreadable, path); return }
            report.add(.found, path)
            if !synced.contains(where: { path.hasPrefix($0.path + "/") }) { report.outside += 1 }
            return
        }
        let code = errno
        guard code == ENOENT || code == ENOTDIR else { report.add(.unreadable, path); return }
        if let candidate = candidate(for: path) { report.add(.otherPath, path, candidate: candidate); return }
        let parts = path.split(separator: "/", maxSplits: 2).map(String.init)
        if path.hasPrefix(volumes + "/") {
            let name = path.dropFirst(volumes.count + 1).prefix { $0 != "/" }
            let disk = volumes + "/" + name
            let online = disks[disk] ?? mounted(disk)
            disks[disk] = online
            report.add(online ? .missing : .volumeOffline, path)
        } else if parts.count > 2, parts[0] == "Users", parts[1] != "Shared", !path.hasPrefix(home + "/") {
            report.add(.otherPath, path)
        } else if let drive = parts.first, drive.count == 2, drive.hasSuffix(":") {
            report.add(.otherPath, path)
        } else {
            report.add(.missing, path)
        }
    }

    private func candidate(for path: String) -> String? {
        for root in synced {
            let marker = "/" + root.lastPathComponent + "/"
            guard !path.hasPrefix(root.path + "/"), let range = path.range(of: marker) else { continue }
            let other = root.path + "/" + path[range.upperBound...]
            var info = stat()
            if stat(other, &info) == 0, info.st_mode & S_IFMT == S_IFREG { return other }
        }
        return nil
    }

    // Recent edits can still sit in the write-ahead log beside the database.
    private static func databaseDate(_ library: URL) -> Date? {
        guard let main = modified(library.child("master.db")) else { return nil }
        var info = stat()
        let log = library.child("master.db-wal")
        guard stat(log.path, &info) == 0, info.st_size > 0, let later = modified(log) else { return main }
        return max(main, later)
    }

    private static func modified(_ url: URL) -> Date? {
        var info = stat()
        guard stat(url.path, &info) == 0 else { return nil }
        return Date(timeIntervalSince1970: Double(info.st_mtimespec.tv_sec) + Double(info.st_mtimespec.tv_nsec) / 1e9)
    }

    private static func date(_ url: URL) -> String { modified(url).map { " · " + $0.formatted() } ?? "" }
}

enum TrackLocation: Equatable {
    case file(String, otherDisk: Bool)
    case none(String)
}

final class CollectionParser: NSObject, XMLParserDelegate {
    enum Format { case rekordbox, traktor }
    private let format: Format
    private let volumes: String
    private let startupDisk: String?
    private let cancelled: () -> Bool
    private let found: (TrackLocation) -> Void
    private var root: String?
    private var inside = false, collections = 0
    private var expected: Int?
    private var count = 0, entries = 0

    init(_ format: Format, volumes: String, startupDisk: String?, cancelled: @escaping () -> Bool,
         found: @escaping (TrackLocation) -> Void) {
        self.format = format
        self.volumes = volumes
        self.startupDisk = startupDisk
        self.cancelled = cancelled
        self.found = found
    }

    var countNote: String? {
        guard let expected = expected, expected != entries else { return nil }
        return "Source lists \(expected) tracks, \(entries) read"
    }

    func read(_ file: URL) throws {
        let label = format == .rekordbox ? "XML export" : "collection.nml"
        var info = stat()
        guard stat(file.path, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
              let stream = InputStream(url: file) else { throw Failure("Cannot open the " + label + ".") }
        let parser = XMLParser(stream: stream)
        parser.delegate = self
        parser.shouldResolveExternalEntities = false
        guard parser.parse(), !cancelled() else { throw Failure("Incomplete or damaged " + label + ".") }
        guard root == (format == .rekordbox ? "DJ_PLAYLISTS" : "NML"), collections > 0 else {
            throw Failure(format == .rekordbox ? "Not a rekordbox XML export." : "Not a Traktor collection.")
        }
    }

    func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?,
                qualifiedName: String?, attributes: [String: String]) {
        if root == nil { root = name }
        if name == "COLLECTION" {
            inside = true
            collections += 1
            expected = (attributes["Entries"] ?? attributes["ENTRIES"]).flatMap { Int($0) }
            return
        }
        guard inside else { return }
        count += 1
        if count % 512 == 0 && cancelled() { parser.abortParsing(); return }
        if format == .rekordbox, name == "TRACK" {
            entries += 1
            found(Self.rekordbox(attributes["Location"] ?? ""))
        } else if format == .traktor {
            if name == "ENTRY" { entries += 1 }
            if name == "LOCATION" {
                found(Self.traktor(directory: attributes["DIR"] ?? "", file: attributes["FILE"] ?? "",
                                   volume: attributes["VOLUME"] ?? "", volumes: volumes, startupDisk: startupDisk))
            }
        }
    }

    func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
        if name == "COLLECTION" { inside = false }
    }

    static func rekordbox(_ location: String) -> TrackLocation {
        for prefix in ["file://localhost", "file://"] where location.lowercased().hasPrefix(prefix) {
            let raw = String(location.dropFirst(prefix.count))
            guard raw.hasPrefix("/"), let path = raw.removingPercentEncoding, !path.contains("\0") else { break }
            return .file(path, otherDisk: false)
        }
        return .none(location)
    }

    // Traktor separates components with "/:" and stores the volume by name.
    static func traktor(directory: String, file: String, volume: String, volumes: String, startupDisk: String?) -> TrackLocation {
        let folder = directory.replacingOccurrences(of: "/:", with: "/")
        guard folder.hasPrefix("/"), !file.isEmpty, !file.contains("\0"), !folder.contains("\0") else {
            return .none(volume + directory + file)
        }
        let path = (folder.hasSuffix("/") ? folder : folder + "/") + file
        if volume.isEmpty || volume == startupDisk || path.hasPrefix(volumes + "/") { return .file(path, otherDisk: false) }
        let external = volumes + "/" + volume + path
        var info = stat()
        // Same path, but a startup disk with another name on the source Mac.
        if stat(external, &info) != 0, path.split(separator: "/").first == "Users", stat(path, &info) == 0 {
            return .file(path, otherDisk: true)
        }
        return .file(external, otherDisk: false)
    }
}

enum AnalysisFiles {
    // PMAI container, big endian. The PPTH section holds a UTF-16 path.
    static func path(in data: Data) -> String? {
        let bytes = [UInt8](data)
        func number(_ offset: Int) -> Int? {
            guard offset >= 0, offset + 4 <= bytes.count else { return nil }
            return bytes[offset..<offset + 4].reduce(0) { $0 << 8 | Int($1) }
        }
        guard bytes.starts(with: Array("PMAI".utf8)), var offset = number(4), offset >= 12 else { return nil }
        while offset + 16 <= bytes.count {
            guard let length = number(offset + 8), length >= 12 else { return nil }
            if bytes[offset..<offset + 4].elementsEqual("PPTH".utf8) {
                guard let size = number(offset + 12), size >= 2, size % 2 == 0, size <= length,
                      offset + 16 + size <= bytes.count else { return nil }
                let text = String(data: Data(bytes[offset + 16..<offset + 16 + size]), encoding: .utf16BigEndian)
                return text?.split(separator: "\0", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init)
            }
            offset += length
        }
        return nil
    }

    static func visit(_ library: URL, cancelled: () -> Bool, _ body: (String?) -> Void) {
        let folder = library.child("share/PIONEER/USBANLZ")
        guard let list = fm.enumerator(atPath: folder.path) else { return }
        while !cancelled(), autoreleasepool(invoking: { () -> Bool in
            guard let name = list.nextObject() as? String else { return false }
            if (name as NSString).lastPathComponent.uppercased() == "ANLZ0000.DAT" {
                // The path section comes first. Never load whole waveforms.
                let handle = try? FileHandle(forReadingFrom: folder.child(name))
                defer { try? handle?.close() }
                body((try? handle?.read(upToCount: 16384)).flatMap { path(in: $0) })
            }
            return true
        }) {}
    }
}
