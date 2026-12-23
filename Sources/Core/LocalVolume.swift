import Foundation
import Darwin

// Finder writes these on its own when a folder is opened. They are not part of
// a DJ setup and must not turn an untouched Mac into a conflicting one.
func isFinderMetadata(_ name: String) -> Bool { name == ".DS_Store" || name == "._.DS_Store" }

func withoutFinderMetadata(_ tree: Tree) -> Tree {
    guard tree.keys.contains(where: { $0.hasSuffix(".DS_Store") }) else { return tree }
    return tree.filter { path, entry in
        entry.hash == nil || !isFinderMetadata(path.split(separator: "/").last.map(String.init) ?? "")
    }
}

public enum LocalVolume {
    // exFAT and some shares reject RENAME_EXCL. Only transaction-specific UUID
    // names use this fallback, so an existing target always means a stop.
    static func moveExclusively(_ source: URL, to target: URL,
                                rename atomic: (String, String) -> Int32 = { renamex_np($0, $1, UInt32(RENAME_EXCL)) }) throws {
        if atomic(source.path, target.path) == 0 { return }
        let code = errno
        guard [ENOTSUP, EOPNOTSUPP, EINVAL, ENOSYS].contains(code) else { throw posix(code) }
        var info = stat()
        guard lstat(target.path, &info) != 0, errno == ENOENT else { throw posix(EEXIST) }
        guard Darwin.rename(source.path, target.path) == 0 else { throw posix(errno) }
    }

    static func posix(_ code: Int32) -> NSError { NSError(domain: NSPOSIXErrorDomain, code: Int(code)) }

    // Flush the whole volume before a commit marker may refer to its contents.
    static func settle(_ folder: URL) throws {
        if sync_volume_np(folder.path, Int32(SYNC_VOLUME_FULLSYNC | SYNC_VOLUME_WAIT)) == 0 { return }
        let code = errno
        // Network and third-party file systems may not implement the call.
        if [ENOTSUP, EOPNOTSUPP, EINVAL, ENOSYS, ENOTTY, EPERM].contains(code) { Darwin.sync(); return }
        throw posix(code)
    }

    static func flush(_ url: URL) throws {
        let handle = try FileHandle(forWritingTo: url)
        defer { try? handle.close() }
        if fcntl(handle.fileDescriptor, F_FULLFSYNC) != 0 { try handle.synchronize() }
    }

    static func supportsCloning(from source: URL, to folder: URL) -> Bool {
        var a = stat(), b = stat()
        guard stat(source.path, &a) == 0, stat(folder.path, &b) == 0, a.st_dev == b.st_dev else { return false }
        return (try? folder.resourceValues(forKeys: [.volumeSupportsFileCloningKey]))?.volumeSupportsFileCloning == true
    }

    // A clone shares storage with its source until one of them is edited.
    static func clone(_ source: URL, to target: URL) -> Bool {
        guard clonefile(source.path, target.path, UInt32(CLONE_NOFOLLOW)) == 0 else { return false }
        unlock(target)
        return true
    }

    // Finder's Locked flag blocks permission changes and later replacements.
    static func unlock(_ url: URL) {
        var info = stat()
        guard lstat(url.path, &info) == 0, info.st_flags & UInt32(UF_IMMUTABLE | UF_APPEND) != 0 else { return }
        _ = lchflags(url.path, info.st_flags & ~UInt32(UF_IMMUTABLE | UF_APPEND))
    }

    // Installation replaces a folder in one atomic step. Find out before
    // copying whether this folder can be replaced at all.
    public static func replacementProblem(_ root: URL) -> String? {
        let parent = root.deletingLastPathComponent(), name = root.lastPathComponent
        var folder = stat(), above = stat()
        guard stat(parent.path, &above) == 0 else { return "The folder above \"\(name)\" is missing. Create it or connect the volume." }
        let exists = lstat(root.path, &folder) == 0
        if exists, folder.st_dev != above.st_dev {
            return "\"\(name)\" is a whole volume. Choose a folder inside it."
        }
        if exists, access(root.path, Int32(_DELETE_OK)) != 0 {
            return "macOS protects \"\(name)\" from being replaced. Choose a subfolder, for example \(name)/DJ."
        }
        if access(parent.path, W_OK) != 0 { return "No write access to the folder above \"\(name)\"." }
        let values = try? parent.resourceValues(forKeys: [.volumeSupportsSwapRenamingKey, .volumeSupportsExclusiveRenamingKey])
        guard values?.volumeSupportsSwapRenaming == true, values?.volumeSupportsExclusiveRenaming == true else {
            return "\"\(name)\" is on a volume without atomic folder replacement. Use an APFS volume for local libraries and media."
        }
        return nil
    }

    // Copy one regular file with its metadata, never following links.
    static func copyFile(_ source: URL, to target: URL) throws {
        let flags = COPYFILE_ALL | COPYFILE_EXCL | COPYFILE_NOFOLLOW
        guard copyfile(source.path, target.path, nil, copyfile_flags_t(flags)) == 0 else { throw posix(errno) }
    }

    // Walk a tree in a fixed way for every storage type. Foundation leaves out
    // "._name" companions of an existing file here and in the local scan.
    static func walk(_ source: URL, to target: URL, directory: (URL) throws -> Void,
                     file: (URL, URL) throws -> Void) throws {
        var info = stat()
        guard lstat(source.path, &info) == 0 else { throw posix(errno) }
        if info.st_mode & S_IFMT == S_IFDIR {
            try directory(target)
            for name in try fm.contentsOfDirectory(atPath: source.path) where !isFinderMetadata(name) {
                try autoreleasepool {
                    try walk(source.child(name), to: target.child(name), directory: directory, file: file)
                }
            }
            let flags = COPYFILE_METADATA | COPYFILE_NOFOLLOW
            guard copyfile(source.path, target.path, nil, copyfile_flags_t(flags)) == 0 else { throw posix(errno) }
            unlock(target)
            return
        }
        guard info.st_mode & S_IFMT == S_IFREG else { throw Failure("Unsupported file or link: " + source.lastPathComponent) }
        try file(source, target)
        unlock(target)
    }
}

public enum LegacySetup {
    static let keys = ["repo", "library", "media", "t3", "t4", "automatic", "night",
                       "app-rekordbox", "app-Traktor Pro 3", "app-Traktor Pro 4"]

    // Runs once. Settings already made in the current app always win.
    public static func migrate(_ old: [String: Any], to preferences: UserDefaults) {
        guard !preferences.bool(forKey: "importedLegacySetup") else { return }
        for key in keys where preferences.object(forKey: key) == nil {
            if let value = old[key] { preferences.set(value, forKey: key) }
        }
        preferences.set(true, forKey: "importedLegacySetup")
    }
}
