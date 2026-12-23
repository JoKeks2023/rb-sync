import Darwin
import Foundation

// One file or folder that stops a transfer. The path stays on this Mac. It is
// never written to the log, the repository or a device receipt.
public struct FileProblem: Equatable {
    public let url: URL
    public let reason: String
    public init(url: URL, reason: String) {
        self.url = url
        self.reason = reason
    }
    public var name: String { visibleName(url.lastPathComponent) }
}

// Spell out characters that nobody can see in a file name.
public func visibleName(_ name: String) -> String {
    var result = ""
    for scalar in name.unicodeScalars {
        if CharacterSet.controlCharacters.contains(scalar) || (0xF000...0xF0FF).contains(scalar.value) {
            result += "⟨U+" + String(format: "%04X", scalar.value) + "⟩"
        } else { result.unicodeScalars.append(scalar) }
    }
    return result.hasSuffix(" ") ? result.dropLast() + "⟨space⟩" : result
}

// Finds everything that would stop a transfer before the first checksum, so
// one run reports every affected file instead of only the first one.
struct Preflight {
    // Set only if this run may publish to exFAT.
    var destination: URL?
    var poll: () throws -> Void = {}
    var found: (UInt64) -> Void = { _ in }
    private(set) var problems = [FileProblem]()

    init(destination: URL? = nil, poll: @escaping () throws -> Void = {}, found: @escaping (UInt64) -> Void = { _ in }) {
        self.destination = destination
        self.poll = poll
        self.found = found
    }

    private mutating func add(_ url: URL, _ reason: String) { problems.append(FileProblem(url: url, reason: reason)) }

    private static func denied(_ code: Int32) -> String {
        code == EACCES || code == EPERM
            ? "No permission to read. Check the file and Privacy & Security → Files and Folders."
            : "Cannot be read: " + String(cString: strerror(code)) + "."
    }

    mutating func visit(_ url: URL) throws {
        try poll()
        var info = stat()
        guard lstat(url.path, &info) == 0 else {
            let code = errno
            // macOS leaves out a leading byte order mark when it lists a folder.
            let parent = url.deletingLastPathComponent(), marked = "\u{FEFF}" + url.lastPathComponent
            if code == ENOENT, lstat(parent.path + "/" + marked, &info) == 0 {
                add(parent.child(marked), "The name starts with an invisible character that macOS leaves out. Rename it.")
            } else { add(url, Self.denied(code)) }
            return
        }
        switch info.st_mode & S_IFMT {
        case S_IFDIR:
            guard let directory = opendir(url.path) else { add(url, Self.denied(errno)); return }
            closedir(directory)
            let names = try fm.contentsOfDirectory(atPath: url.path).filter { !isFinderMetadata($0) }
            if Set(names).count != names.count { add(url, "Contains two names that differ only in their encoding.") }
            if let destination = destination {
                for (name, reason) in try Self.unstorable(Self.unusual(names), at: destination) { add(url.child(name), reason) }
            }
            for name in names { try autoreleasepool { try visit(url.child(name)) } }
        case S_IFREG:
            let file = open(url.path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
            if file < 0 { add(url, Self.denied(errno)) } else { close(file) }
            found(UInt64(max(0, info.st_size)))
        case S_IFLNK: add(url, "Symbolic links cannot be synced. Use the original file or move the link out of the folder.")
        default: add(url, "Not a regular file. Move it out of the folder.")
        }
    }

    // Only a preselection. It may name too many, the volume decides.
    static func unusual(_ names: [String]) -> [String] {
        let special = CharacterSet(charactersIn: "\"*/:<>?\\|").union(.controlCharacters)
            .union(CharacterSet(charactersIn: "\u{F000}"..."\u{F0FF}"))
        var groups = [String: [String]]()
        for name in names {
            groups[name.decomposedStringWithCanonicalMapping.lowercased().uppercased(), default: []].append(name)
        }
        return groups.values.flatMap { group in
            group.count > 1 ? group : group.filter {
                $0.rangeOfCharacter(from: special) != nil || $0.hasSuffix(" ") || $0.hasSuffix(".") || $0.utf16.count > 200
            }
        }.sorted()
    }

    // macOS stores nearly every name on exFAT, including those Windows forbids.
    // Create empty files with the names on the real volume and read them back.
    static func unstorable(_ names: [String], at destination: URL) throws -> [(String, String)] {
        guard !names.isEmpty else { return [] }
        let folder = destination.child(".RB-Probe-" + UUID().uuidString)
        try folder.make()
        defer { try? fm.removeItem(at: folder) }
        var result = [(String, String)](), created = [String]()
        for name in names {
            let file = open(folder.path + "/" + name, O_CREAT | O_EXCL | O_WRONLY | O_CLOEXEC | O_NOFOLLOW, 0o600)
            if file >= 0 { close(file); created.append(name); continue }
            let code = errno
            switch code {
            case EEXIST: result.append((name, "Another name in this folder is the same on the destination. Rename one of them."))
            case ENAMETOOLONG: result.append((name, "The name is too long for the destination. Shorten it."))
            case EINVAL, EILSEQ: result.append((name, "The destination cannot store this name. Rename it or use APFS."))
            default: throw LocalVolume.posix(code)
            }
        }
        let stored = Set(try fm.contentsOfDirectory(atPath: folder.path))
        for name in created where !stored.contains(name) {
            result.append((name, "The destination changes this name. Rename it or use APFS."))
        }
        return result
    }

    func finish() throws {
        guard let first = problems.first else { return }
        let text = problems.count == 1
            ? "1 item cannot be synced: " + first.name + ". " + first.reason
            : "\(problems.count) items cannot be synced. Fix the listed items and retry."
        throw Failure(text + " No files were transferred.", problems: problems)
    }
}
