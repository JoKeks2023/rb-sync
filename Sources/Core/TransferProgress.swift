import Foundation
import Darwin

public struct TransferProgress {
    public let phase: String
    public let files, totalFiles, cached: Int
    public let bytes, totalBytes: UInt64
    public let bytesPerSecond: Double
    public let remaining: TimeInterval?
    public let fraction: Double?
}

// A meter belongs to a single synchronous operation. Dispatch only throttled
// snapshots to the UI, never the meter itself.
final class TransferMeter {
    let sink: (TransferProgress) -> Void
    let now: () -> Double
    private var title = ""
    private var files = 0, count = 0, cached = 0
    private var bytes: UInt64 = 0, total: UInt64 = 0, skipped: UInt64 = 0
    private var started = 0.0, last = 0.0
    private var measuring = false
    private var copyOffset: UInt64 = 0

    init(sink: @escaping (TransferProgress) -> Void, now: @escaping () -> Double = { ProcessInfo.processInfo.systemUptime }) {
        self.sink = sink
        self.now = now
    }

    func begin(_ name: String, tree: Tree? = nil) {
        title = name
        files = 0; count = 0; cached = 0
        bytes = 0; total = 0; skipped = 0
        measuring = tree != nil
        if let tree = tree {
            for entry in tree.values where entry.hash != nil {
                count += 1
                total &+= entry.size
            }
        }
        started = now()
        emit(force: true)
    }

    func inventory(_ roots: [URL], control: TransferControl? = nil) throws {
        begin("Counting local files")
        func walk(_ url: URL) throws {
            try control?.poll()
            var info = stat()
            guard lstat(url.path, &info) == 0 else { throw Failure("Cannot inspect a local entry.") }
            switch info.st_mode & S_IFMT {
            case S_IFDIR:
                for name in try fm.contentsOfDirectory(atPath: url.path) where !isFinderMetadata(name) { try walk(url.child(name)) }
            case S_IFREG:
                files += 1
                bytes += UInt64(info.st_size)
                emit()
            default: throw Failure("Unsupported file or link: " + url.lastPathComponent)
            }
        }
        for root in roots where try root.exists() { try walk(root) }
        count = files
        total = bytes
        bytes = 0
        files = 0
        measuring = true
        title = "Calculating local SHA-256 checksums"
        started = now()
        emit(force: true)
    }

    func add(_ size: UInt64) {
        bytes &+= size
        emit()
    }

    func file(cachedSize: UInt64? = nil) {
        if let size = cachedSize {
            bytes &+= size
            skipped &+= size
            cached += 1
        }
        files += 1
        emit(force: files == count)
    }

    private func emit(force: Bool = false) {
        let time = now()
        guard force || time - last >= 0.2 else { return }
        last = time
        let elapsed = time - started
        let rate = elapsed > 0.25 ? Double(bytes &- skipped) / elapsed : 0
        let determinate = measuring && count > 0 && files <= count && bytes <= total
        let fraction = total > 0 ? Double(bytes) / Double(total) : Double(files) / Double(max(1, count))
        let eta = determinate && elapsed >= 1 && rate > 0 && bytes < total ? Double(total - bytes) / rate : nil
        sink(TransferProgress(phase: title, files: files, totalFiles: count, cached: cached,
                              bytes: bytes, totalBytes: total, bytesPerSecond: rate, remaining: eta,
                              fraction: determinate ? min(fraction, files < count ? 0.999 : 1) : nil))
    }

    fileprivate func copyEvent(_ what: Int32, _ stage: Int32, _ state: copyfile_state_t?) {
        guard what == COPYFILE_COPY_DATA || what == COPYFILE_RECURSE_FILE else { return }
        if stage == COPYFILE_START { copyOffset = 0 }
        if stage == COPYFILE_PROGRESS || stage == COPYFILE_FINISH {
            var n: off_t = 0
            if copyfile_state_get(state, UInt32(COPYFILE_STATE_COPIED), &n) == 0, n > 0, UInt64(n) > copyOffset {
                add(UInt64(n) - copyOffset)
                copyOffset = UInt64(n)
            }
        }
        if what == COPYFILE_RECURSE_FILE && stage == COPYFILE_FINISH { file() }
    }

    func copy(_ source: URL, to destination: URL) throws {
        guard let state = copyfile_state_alloc() else { throw Failure("Cannot allocate copy state.") }
        defer { copyfile_state_free(state) }
        let callback: copyfile_callback_t = { what, stage, state, _, _, context in
            if stage == COPYFILE_ERR || what == COPYFILE_RECURSE_ERROR { return COPYFILE_QUIT }
            if let context = context {
                Unmanaged<TransferMeter>.fromOpaque(context).takeUnretainedValue().copyEvent(what, stage, state)
            }
            return COPYFILE_CONTINUE
        }
        let pointer = unsafeBitCast(callback, to: UnsafeRawPointer.self)
        guard copyfile_state_set(state, UInt32(COPYFILE_STATE_STATUS_CB), pointer) == 0,
              copyfile_state_set(state, UInt32(COPYFILE_STATE_STATUS_CTX), Unmanaged.passUnretained(self).toOpaque()) == 0 else {
            throw Failure("Cannot monitor file copy.")
        }
        let flags = copyfile_flags_t(COPYFILE_ALL | COPYFILE_EXCL | COPYFILE_RECURSIVE | COPYFILE_NOFOLLOW)
        let result = withExtendedLifetime(self) { copyfile(source.path, destination.path, state, flags) }
        if result != 0 { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
    }
}

// A small, fixed vocabulary keeps paths, identifiers and raw system messages out of diagnostics.
public enum TransferDiagnostics {
    public static func paths(_ report: TrackReport, at date: Date = Date()) -> String {
        let deck = ["rekordbox", "Traktor Pro 3", "Traktor Pro 4"].contains(report.app) ? report.app : "library"
        let counts = TrackState.allCases.filter { report.counts[$0, default: 0] > 0 }
            .map { $0.rawValue + "=" + String(report.counts[$0]!) }
        return ([ISO8601DateFormatter().string(from: date), "paths", deck, "\(report.verdict)"] + counts).joined(separator: "  ")
    }

    public static func event(command: String, phase: String?, error: Error?, at date: Date = Date()) -> String {
        let actions = ["push", "pull", "sync", "automatic", "status", "verify", "restore",
                       "launch", "onMount", "resumeSSD", "forgetSSD", "history"]
        let action = actions.contains(command) ? command : "operation"
        let step = ["Counting", "Calculating", "Checking", "Comparing", "Copying", "Verifying",
                    "Rechecking", "Writing", "Finalizing", "Installing", "Preparing", "Staging"]
            .first { phase?.hasPrefix($0) == true } ?? "setup"
        var result = "OK"
        if let failure = error as? Failure {
            result = "RB-" + String(failure.code)
            if failure.code == 5 {
                for tag in ["ENOSPC", "EDQUOT", "Cocoa", "reserve", "Insufficient space",
                            "External SSD", "Local staging", "local state", "Repository"] where failure.message.contains(tag) {
                    result += " " + tag
                }
            }
        } else if let error = error {
            let e = error as NSError
            if e.domain == NSPOSIXErrorDomain { result = "POSIX-" + String(e.code) }
            else if e.domain == NSCocoaErrorDomain { result = "Cocoa-" + String(e.code) }
            else { result = "error" }
        }
        return [ISO8601DateFormatter().string(from: date), action, step, result].joined(separator: "  ")
    }
}
