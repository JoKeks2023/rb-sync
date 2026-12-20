import Foundation
import CoreServices

// The event log is only a negative signal. Never accept a cache hit on the
// strength of an empty event list alone, even for an idle local volume.
final class EventReplay {
    private let done = DispatchSemaphore(value: 0)
    private var unreliable = false
    private var paths = Set<String>()

    private func receive(_ path: String, _ flags: FSEventStreamEventFlags) {
        let invalid = kFSEventStreamEventFlagMustScanSubDirs | kFSEventStreamEventFlagUserDropped
            | kFSEventStreamEventFlagKernelDropped | kFSEventStreamEventFlagEventIdsWrapped
            | kFSEventStreamEventFlagRootChanged | kFSEventStreamEventFlagMount | kFSEventStreamEventFlagUnmount
        if flags & UInt32(invalid) != 0 { unreliable = true }
        if flags & UInt32(kFSEventStreamEventFlagHistoryDone) != 0 {
            done.signal()
        } else {
            paths.insert(path)
        }
    }

    static func changes(_ roots: [URL], since id: UInt64) -> Set<String>? {
        guard id > 0, id <= FSEventsGetCurrentEventId() else { return nil }
        let replay = EventReplay()
        let queue = DispatchQueue(label: "com.jokeks2023.rbsync.replay")
        var context = FSEventStreamContext(version: 0, info: Unmanaged.passUnretained(replay).toOpaque(),
                                           retain: nil, release: nil, copyDescription: nil)
        let flags = kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagWatchRoot
        let paths = roots.map { $0.resolvingSymlinksInPath().path } as CFArray
        guard let stream = FSEventStreamCreate(nil, { _, info, count, raw, flags, _ in
            guard let info = info else { return }
            let replay = Unmanaged<EventReplay>.fromOpaque(info).takeUnretainedValue()
            let names = raw.assumingMemoryBound(to: UnsafePointer<CChar>.self)
            for i in 0..<count { replay.receive(String(cString: names[i]), flags[i]) }
        }, &context, paths, id, 0.05, UInt32(flags)) else { return nil }
        FSEventStreamSetDispatchQueue(stream, queue)
        let started = FSEventStreamStart(stream)
        let completed = started && replay.done.wait(timeout: .now() + 2) == .success
        return queue.sync {
            if started { FSEventStreamStop(stream) }
            FSEventStreamInvalidate(stream)
            FSEventStreamRelease(stream)
            return completed && !replay.unreliable ? replay.paths : nil
        }
    }
}

struct FileStamp: Codable, Equatable {
    let device: Int32
    let inode: UInt64
    let size: Int64
    let mode: UInt16
    let modified, modifiedNS, changed, changedNS, born, bornNS: Int

    init(_ info: stat) {
        device = info.st_dev
        inode = info.st_ino
        size = info.st_size
        mode = info.st_mode
        modified = info.st_mtimespec.tv_sec
        modifiedNS = info.st_mtimespec.tv_nsec
        changed = info.st_ctimespec.tv_sec
        changedNS = info.st_ctimespec.tv_nsec
        born = info.st_birthtimespec.tv_sec
        bornNS = info.st_birthtimespec.tv_nsec
    }
}

struct QuickCache: Codable {
    let repository: UUID
    let snapshot: UUID
    let roots: [String]
    let event: UInt64
    let stamps: [String: FileStamp]
}

final class QuickScan {
    let event = FSEventsGetCurrentEventId()
    private var previous: [String: FileStamp] = [:]
    private var dirty = Set<String>()
    private var stamps: [String: FileStamp] = [:]
    private(set) var hits = 0

    func prepare(file: URL, repository: UUID, snapshot: UUID, roots: [URL],
                 replay: ([URL], UInt64) -> Set<String>?) {
        guard let cached: QuickCache = try? file.read(),
              cached.repository == repository, cached.snapshot == snapshot,
              cached.roots == roots.map({ $0.path }), cached.event <= event,
              roots.allSatisfy({ (try? $0.resourceValues(forKeys: [.volumeIsLocalKey]).volumeIsLocal) == true }),
              let changes = replay(roots, cached.event) else { return }
        previous = cached.stamps
        dirty = changes
    }

    func reuse(_ path: String, stamp: FileStamp, entry: Entry?) -> Entry? {
        stamps[path] = stamp
        guard let entry = entry, entry.hash != nil, previous[path] == stamp,
              entry.size == stamp.size, entry.mode == Int(stamp.mode & 0o7777),
              !dirty.contains(path) else { return nil }
        hits += 1
        return entry
    }

    func persist(file: URL, repository: UUID, snapshot: UUID, roots: [URL]) {
        let cache = QuickCache(repository: repository, snapshot: snapshot, roots: roots.map { $0.path },
                               event: event, stamps: stamps)
        try? file.save(cache)
    }

}
