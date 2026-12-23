import XCTest
@testable import RBSyncCore

// Real file systems on synthetic disk images. No physical disk is touched.
// Opt-in only: set RB_DISK_IMAGE_TESTS=1 in a private scheme. Without it these
// tests are skipped before anything is created or mounted.
private final class DiskImage {
    let file: URL
    private(set) var mount: URL

    private static func run(_ arguments: [String]) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/hdiutil")
        process.arguments = arguments
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { throw XCTSkip("Disk images are unavailable: " + arguments[0]) }
    }

    init(_ kind: String, megabytes: Int, below root: URL) throws {
        guard ProcessInfo.processInfo.environment["RB_DISK_IMAGE_TESTS"] == "1" else {
            throw XCTSkip("Disk image tests are opt-in.")
        }
        file = root.child(UUID().uuidString + ".dmg")
        mount = root.child("Volume-" + UUID().uuidString.prefix(8))
        try Self.run(["create", "-size", "\(megabytes)m", "-fs", kind, "-volname", "RBTEST", "-quiet", file.path])
        try attach()
    }

    func attach(at other: URL? = nil) throws {
        if let other = other { mount = other }
        if !(try mount.exists()) { try mount.make() }
        try Self.run(["attach", file.path, "-nobrowse", "-quiet", "-mountpoint", mount.path])
    }
    func detach() throws { try Self.run(["detach", mount.path, "-force", "-quiet"]) }
    deinit { try? detach() }
}

extension SyncTests {
    private func temporary(_ body: (URL) throws -> Void) throws {
        let root = fm.temporaryDirectory.resolvingSymlinksInPath().child(UUID().uuidString)
        try root.make()
        defer { try? fm.removeItem(at: root) }
        try body(root)
    }

    private func device(_ root: URL, _ name: String, disk: ExternalSSD, create: Bool) throws -> Sync {
        let folder = root.child(name)
        try folder.make()
        let engine = Sync(repo: folder.child("unused"), local: folder.child("library"), state: folder.child(disk.directory),
                          media: [folder.child("Tracks")], report: { _ in }, check: {})
        if create {
            try engine.local.make()
            try engine.media[0].make()
            try writeVersion(engine, 1)
        }
        return engine
    }

    private func repository(on image: DiskImage) throws -> (ExternalSSD, URL) {
        let folder = image.mount.child("RB-Sync")
        try folder.make()
        let id = UUID()
        try Sync.initializeRepository(folder, identifier: id)
        return (ExternalSSD(volume: UUID(), path: ["RB-Sync"], repository: id), folder)
    }

    private func setAttribute(_ url: URL, _ name: String = "com.apple.metadata:test") {
        XCTAssertEqual(setxattr(url.path, name, "value", 5, 0, 0), 0)
    }

    func testRealExFATRoundTrip() throws {
        try temporary { root in
            let image = try DiskImage("ExFAT", megabytes: 200, below: root)
            let (disk, folder) = try repository(on: image)
            XCTAssertTrue(try VolumeLayout.read(folder).exFAT)
            let a = try device(root, "A", disk: disk, create: true)
            let music = a.media[0]
            // A companion that belongs to the user, next to a file with attributes.
            let song = music.child("song.wav"), companion = music.child("._song.wav")
            try Data([0, 5, 22, 7, 0, 2, 0, 0] + [UInt8](repeating: 9, count: 300)).write(to: companion)
            setAttribute(song)
            let tagged = music.child("Müsic 音楽.wav")
            try Data(repeating: 5, count: 3_000_000).write(to: tagged)
            setAttribute(tagged)
            try fm.setAttributes([.posixPermissions: 0o444], ofItemAtPath: tagged.path)
            let locked = music.child("locked.wav")
            try Data([4]).write(to: locked)
            XCTAssertEqual(chflags(locked.path, UInt32(UF_IMMUTABLE)), 0)
            defer { _ = chflags(locked.path, 0) }
            try music.child("Empty").make()
            try Data([1]).write(to: music.child(".DS_Store"))
            let expected = try a.scan(music)
            XCTAssertNil(expected["/.DS_Store"])

            try disk.transfer(a, ["push"], folder: folder)
            try disk.transfer(a, ["verify"], folder: folder)
            XCTAssertEqual(try a.scan(music), expected)

            let b = try device(root, "B", disk: disk, create: false)
            try disk.transfer(b, ["pull"], folder: folder)
            XCTAssertEqual(try b.scan(b.media[0]), expected)
            try disk.transfer(b, ["verify"], folder: folder)
            XCTAssertGreaterThan(getxattr(b.media[0].child("Müsic 音楽.wav").path, "com.apple.metadata:test", nil, 0, 0, 0), 0)

            // Return trip as a delta with an interrupted copy.
            try Data(repeating: 6, count: 5_000_000).write(to: b.media[0].child("new.wav"))
            var broken = b, blocks = 0
            broken.checkpoint = { if $0 == "ssdBlockWritten" { blocks += 1; if blocks == 3 { throw Failure("Stop") } } }
            XCTAssertThrowsError(try disk.transfer(broken, ["push"], folder: folder))
            try disk.transfer(b, ["resumeSSD"], folder: folder)
            try disk.transfer(a, ["pull"], folder: folder)
            XCTAssertEqual(try a.scan(music), try b.scan(b.media[0]))
            try disk.transfer(a, ["verify"], folder: folder)
        }
    }

    func testRealExFATKeepsUnusualNames() throws {
        try temporary { root in
            let image = try DiskImage("ExFAT", megabytes: 200, below: root)
            let (disk, folder) = try repository(on: image)
            let a = try device(root, "A", disk: disk, create: true)
            let b = try device(root, "B", disk: disk, create: false)
            let names = ["one & two\u{200B} - 2A.mp3", "q?*:<>|\"\\.mp3", "end.", "space ", "line\n.mp3", "tab\u{1}.mp3",
                         "Straße.mp3", "STRASSE.mp3x", "b\u{FEFF}om.mp3", "é?.mp3"]
            for name in names {
                let url = a.media[0].child(name)
                try Data(name.utf8).write(to: url)
                setAttribute(url)
            }
            try a.media[0].child("AC: DC?").make()
            try Data([7]).write(to: a.media[0].child("AC: DC?").child("Who?.mp3"))
            let expected = try a.scan(a.media[0])
            try disk.transfer(a, ["push"], folder: folder)
            try disk.transfer(a, ["verify"], folder: folder)
            try image.detach()
            try image.attach()
            try disk.transfer(b, ["pull"], folder: folder)
            try disk.transfer(b, ["verify"], folder: folder)
            XCTAssertEqual(try b.scan(b.media[0]), expected)
            XCTAssertFalse(try fm.contentsOfDirectory(atPath: folder.path).contains { $0.hasPrefix(".RB-Probe-") })

            // A private-use character that macOS itself maps to "?" on exFAT.
            let refused = a.media[0].child("p\u{F025}.mp3")
            try Data([1]).write(to: refused)
            try fm.createSymbolicLink(at: a.media[0].child("link"), withDestinationURL: refused)
            try Data([1]).write(to: a.media[0].child("\u{FEFF}bom.mp3"))
            XCTAssertThrowsError(try disk.transfer(a, ["push"], folder: folder)) { error in
                XCTAssertEqual(Set((error as? Failure)?.problems.map(\.name) ?? []), ["p⟨U+F025⟩.mp3", "link", "⟨U+FEFF⟩bom.mp3"])
            }
            XCTAssertEqual(try Preflight.unstorable(["Song", "song", "Straße", "STRASSE"], at: folder).map { $0.0 }, ["song"])
        }
    }

    func testRealDiskFullKeepsHeadAndResumes() throws {
        for kind in ["ExFAT", "APFS"] {
            try temporary { root in
                let image = try DiskImage(kind, megabytes: 80, below: root)
                let (disk, folder) = try repository(on: image)
                var a = try device(root, "A", disk: disk, create: true)
                try disk.transfer(a, ["push"], folder: folder)
                let head: UUID = try folder.child("HEAD.json").read()
                try Data(repeating: 7, count: 30_000_000).write(to: a.media[0].child("large.wav"))
                let ballast = image.mount.child("ballast")
                let free = try a.capacity(image.mount)
                try Data(count: Int(free) - 20_000_000).write(to: ballast)
                XCTAssertThrowsError(try disk.transfer(a, ["push"], folder: folder)) {
                    XCTAssertTrue((($0 as? Failure)?.message ?? "").contains("Insufficient space"), "\($0)")
                }
                // A wrong estimate still has to end in a clean, resumable stop.
                let measured = a.capacity
                a.capacity = { _ in UInt64.max }
                XCTAssertThrowsError(try disk.transfer(a, ["push"], folder: folder)) {
                    XCTAssertEqual(($0 as? Failure)?.code, 5, "\($0)")
                    XCTAssertTrue((($0 as? Failure)?.message ?? "").contains("ENOSPC"), "\($0)")
                }
                XCTAssertEqual(try folder.child("HEAD.json").read() as UUID, head)
                XCTAssertTrue(ExternalSSD.interrupted(a.state))
                try fm.removeItem(at: ballast)
                a.capacity = measured
                try disk.transfer(a, ["resumeSSD"], folder: folder)
                try disk.transfer(a, ["verify"], folder: folder)
            }
        }
    }

    func testForcedDetachAndRemountElsewhere() throws {
        for kind in ["ExFAT", "APFS"] {
            try temporary { root in
                let image = try DiskImage(kind, megabytes: 120, below: root)
                let (disk, folder) = try repository(on: image)
                let a = try device(root, "A", disk: disk, create: true)
                try disk.transfer(a, ["push"], folder: folder)
                try Data(repeating: 7, count: 20_000_000).write(to: a.media[0].child("large.wav"))
                var broken = a, blocks = 0
                broken.checkpoint = { point in
                    guard point == "ssdBlockWritten" else { return }
                    blocks += 1
                    if blocks == 6 { try image.detach() }
                }
                XCTAssertThrowsError(try disk.transfer(broken, ["push"], folder: folder))
                XCTAssertTrue(ExternalSSD.interrupted(a.state))
                let other = root.child("Volume-again")
                try image.attach(at: other)
                let moved = other.child("RB-Sync")
                try disk.transfer(a, ["onMount"], folder: moved)
                try disk.transfer(a, ["verify"], folder: moved)
                let b = try device(root, "B", disk: disk, create: false)
                // Losing the disk during a pull leaves the destination untouched.
                var reader = b
                blocks = 0
                reader.checkpoint = { point in
                    guard point == "ssdBlockWritten" else { return }
                    blocks += 1
                    if blocks == 6 { try image.detach() }
                }
                XCTAssertThrowsError(try disk.transfer(reader, ["pull"], folder: moved))
                XCTAssertFalse(try b.media[0].exists())
                try image.attach()
                try disk.transfer(b, ["resumeSSD"], folder: moved)
                XCTAssertEqual(try b.scan(b.media[0]), try a.scan(a.media[0]))
            }
        }
    }

    func testEstimateCoversRealAllocation() throws {
        for kind in ["ExFAT", "APFS"] {
            try temporary { root in
                let image = try DiskImage(kind, megabytes: 200, below: root)
                let (disk, folder) = try repository(on: image)
                let a = try device(root, "A", disk: disk, create: true)
                for i in 0..<40 {
                    let group = a.local.child("group-\(i)")
                    try group.make()
                    for j in 0..<25 { try Data(repeating: 1, count: 1 + (i * j) % 9000).write(to: group.child("\(j).dat")) }
                }
                let estimate = try VolumeLayout.read(folder).cost(try a.scan(a.local))
                let before = try a.capacity(image.mount)
                try disk.transfer(a, ["push"], folder: folder)
                try LocalVolume.settle(image.mount)
                let used = before - min(before, try a.capacity(image.mount))
                print("ALLOCATION", kind, estimate, used)
                XCTAssertLessThan(used, estimate + 16 * 1024 * 1024)
            }
        }
    }

    func testVolumeIdentityOnARealMount() throws {
        try temporary { root in
            let image = try DiskImage("APFS", megabytes: 60, below: root)
            guard ExternalSSD.identifier(image.mount) != nil else { throw XCTSkip("Image is not reported as external.") }
            let folder = image.mount.child("RB-Sync")
            try folder.make()
            let disk = try ExternalSSD.select(folder, initialize: true)
            XCTAssertEqual(try disk.location().folder.path, folder.path)
            let a = try device(root, "A", disk: disk, create: true)
            try disk.execute(a, ["push"])
            try disk.execute(a, ["verify"])
            try image.detach()
            XCTAssertThrowsError(try disk.execute(a, ["status"])) { XCTAssertEqual(($0 as? Failure)?.code, 8) }
            try image.attach(at: root.child("Elsewhere"))
            try disk.execute(a, ["verify"])
        }
    }

    func testFinderMetadataNeverCausesConflicts() throws {
        try fixture { a, b in
            for folder in [a.media[0], b.media[0], b.local] { try Data([UInt8.random(in: 1...9)]).write(to: folder.child(".DS_Store")) }
            try a.execute(["push"])
            // Finder also touches the repository. That is not corruption.
            let head: UUID = try a.repo.child("HEAD.json").read()
            try b.execute(["pull"])
            try assertVersion(b, 2)
            try Data([1]).write(to: a.repo.child("snapshots").child(head.uuidString).child("library/.DS_Store"))
            try Data([1]).write(to: b.media[0].child(".DS_Store"))
            try b.execute(["verify"])
            // Versions written by 0.2.4 listed the file. They stay readable.
            let manifest = a.repo.child("snapshots").child(head.uuidString).child("manifest.json")
            var old: Snapshot = try manifest.read()
            old.files["/.DS_Store"] = Entry(mode: 420, size: 1, hash: "old")
            old.digest = fingerprint(old.files)
            try manifest.save(old)
            try b.execute(["verify"])
            try b.execute(["restore", head.uuidString])
            try writeVersion(b, 5)
            try b.execute(["push"])
            try a.execute(["pull"])
            try assertVersion(a, 5)
        }
    }

    func testFinderFolderCountsAsEmptyDestination() throws {
        try fixture { a, _ in
            let root = a.state.deletingLastPathComponent().child("fresh")
            try root.make()
            let c = Sync(repo: a.repo, local: root.child("library"), state: root.child("state"),
                         media: [root.child("Tracks")], report: { _ in }, check: {})
            for folder in [c.local, c.media[0]] { try folder.make(); try Data([1]).write(to: folder.child(".DS_Store")) }
            try c.execute(["pull"])
            try assertVersion(c, 1)
        }
    }

    func testLockedAndReadOnlyFilesTransfer() throws {
        try fixture { a, b in
            let locked = a.media[0].child("locked.wav"), readOnly = a.media[0].child("read-only.wav")
            try Data([1]).write(to: locked)
            try Data(repeating: 3, count: 2_500_000).write(to: readOnly)
            try fm.setAttributes([.posixPermissions: 0o444], ofItemAtPath: readOnly.path)
            XCTAssertEqual(chflags(locked.path, UInt32(UF_IMMUTABLE)), 0)
            defer { _ = chflags(locked.path, 0) }
            let disk = try testDisk(a)
            var broken = a
            broken.checkpoint = { if $0 == "uploaded" { throw Failure("Stop") } }
            XCTAssertThrowsError(try disk.transfer(broken, ["push"], folder: a.repo))
            try disk.transfer(a, ["resumeSSD"], folder: a.repo)
            var reader = b, copies = 0
            reader.checkpoint = { if $0.hasPrefix("ssdBlock") { copies += 1; if copies == 5 { throw Failure("Stop") } } }
            XCTAssertThrowsError(try disk.transfer(reader, ["pull"], folder: b.repo))
            try disk.transfer(b, ["resumeSSD"], folder: b.repo)
            XCTAssertEqual(try b.scan(b.media[0]), try a.scan(a.media[0]))
            // A later pull has to replace the folder again.
            try writeVersion(a, 3)
            try disk.transfer(a, ["push"], folder: a.repo)
            try disk.transfer(b, ["pull"], folder: b.repo)
            try assertVersion(b, 3)
        }
    }

    func testUnchangedTracksAreClonedNotCopied() throws {
        try fixture { a, b in
            guard LocalVolume.supportsCloning(from: a.local, to: a.state) else { throw XCTSkip("Requires APFS") }
            let bytes = Data(repeating: 9, count: 60 * 1024 * 1024)
            try bytes.write(to: a.media[0].child("long-set.wav"))
            try a.execute(["push"])
            try b.execute(["pull"])
            try Data([3]).write(to: a.media[0].child("song.wav"))
            // Far less than the media folder needs, but enough for one small track.
            var sender = a, receiver = b
            sender.capacity = { _ in 18 * 1024 * 1024 }
            receiver.capacity = sender.capacity
            try sender.execute(["push"])
            try receiver.execute(["pull"])
            XCTAssertEqual(try b.scan(b.media[0]), try a.scan(a.media[0]))
            // The retained backup must stay independent of the active folder.
            let backups = try fm.contentsOfDirectory(at: b.local.deletingLastPathComponent(), includingPropertiesForKeys: nil)
                .filter { $0.lastPathComponent.hasPrefix("RB-Backup-") && fm.fileExists(atPath: $0.child("long-set.wav").path) }
            let backup = try XCTUnwrap(backups.first)
            let handle = try FileHandle(forWritingTo: b.media[0].child("long-set.wav"))
            try handle.write(contentsOf: Data([1, 2, 3]))
            try handle.close()
            XCTAssertEqual(try Data(contentsOf: backup.child("long-set.wav")), bytes)
        }
    }

    func testRealVolumesThatCannotBeReplaced() throws {
        try temporary { root in
            let image = try DiskImage("ExFAT", megabytes: 40, below: root)
            XCTAssertTrue((LocalVolume.replacementProblem(image.mount) ?? "").contains("whole volume"))
            let onExFAT = image.mount.child("Tracks")
            try onExFAT.make()
            XCTAssertTrue((LocalVolume.replacementProblem(onExFAT) ?? "").contains("APFS"))
        }
    }

    func testUnreplaceableFoldersStopBeforeCopying() throws {
        try temporary { root in
            let music = root.child("Music")
            try music.make()
            XCTAssertNil(LocalVolume.replacementProblem(music))
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/bin/chmod")
            process.arguments = ["+a", "everyone deny delete", music.path]
            try process.run()
            process.waitUntilExit()
            XCTAssertTrue((LocalVolume.replacementProblem(music) ?? "").contains("protects"))
            XCTAssertTrue((LocalVolume.replacementProblem(root.child("a/b")) ?? "").contains("missing"))
            let clear = Process()
            clear.executableURL = URL(fileURLWithPath: "/bin/chmod")
            clear.arguments = ["-N", music.path]
            try clear.run()
            clear.waitUntilExit()
        }
        try fixture { a, b in
            try a.execute(["push"])
            var blocked = b, copied = false
            blocked.replacementProblem = { _ in "Protected folder" }
            blocked.checkpoint = { _ in copied = true }
            XCTAssertThrowsError(try blocked.execute(["pull"]))
            XCTAssertFalse(copied)
            try assertVersion(b, 1)
        }
    }

    // exFAT answers ENOTSUP to an exclusive rename. Up to 0.2.4 this stopped
    // every publication after the complete copy, and recovery as well.
    func testPublishAndRecoverWithoutExclusiveRename() throws {
        try fixture { gig, studio in
            let disk = try testDisk(gig)
            var a = gig, b = studio, refused = 0
            a.layout = { _ in VolumeLayout(unit: 131072, exFAT: true) }
            b.layout = a.layout
            a.exclusiveRename = { _, _ in refused += 1; errno = ENOTSUP; return -1 }
            var broken = a
            broken.checkpoint = { if $0 == "beforeHead" { throw Failure("Stop") } }
            XCTAssertThrowsError(try disk.transfer(broken, ["push"], folder: a.repo))
            XCTAssertThrowsError(try disk.transfer(a, ["status"], folder: a.repo)) { XCTAssertEqual(($0 as? Failure)?.code, 6) }
            try disk.transfer(a, ["resumeSSD"], folder: a.repo)
            XCTAssertEqual(refused, 3)
            try disk.transfer(a, ["verify"], folder: a.repo)
            try disk.transfer(b, ["pull"], folder: b.repo)
            try assertVersion(b, 2)
        }
    }

    // Leftovers from an earlier exFAT or NAS copy sit next to many tracks.
    func testAppleDoubleLeftoversDoNotBlockTransfers() throws {
        try fixture { a, b in
            let music = a.media[0]
            try Data([0, 5, 22, 7, 0, 2, 0, 0, 9]).write(to: music.child("._song.wav"))
            try Data([7]).write(to: music.child("._orphan.wav"))
            let disk = try testDisk(a)
            var sender = a, receiver = b
            sender.layout = { _ in VolumeLayout(unit: 131072, exFAT: true) }
            receiver.layout = sender.layout
            try disk.transfer(sender, ["push"], folder: a.repo)
            try disk.transfer(sender, ["verify"], folder: a.repo)
            try disk.transfer(receiver, ["pull"], folder: b.repo)
            XCTAssertEqual(try b.scan(b.media[0]), try a.scan(music))
            XCTAssertTrue(try music.child("._song.wav").exists())
        }
    }

    func testExclusiveMoveFallback() throws {
        try temporary { root in
            func unsupported(_: String, _: String) -> Int32 { errno = ENOTSUP; return -1 }
            let source = root.child("a"), target = root.child("b")
            try source.make()
            try target.make()
            XCTAssertThrowsError(try LocalVolume.moveExclusively(source, to: target, rename: unsupported))
            XCTAssertThrowsError(try LocalVolume.moveExclusively(source, to: target))
            XCTAssertTrue(try source.exists())
            try fm.removeItem(at: target)
            try LocalVolume.moveExclusively(source, to: target, rename: unsupported)
            XCTAssertTrue(try target.exists())
            XCTAssertFalse(try source.exists())
        }
    }

    func testDataIsFlushedBeforeHeadAndJournal() throws {
        try fixture { a, b in
            let head = a.repo.child("HEAD.json")
            let old: UUID = try head.read()
            for failing in 1...2 {
                var writer = a, calls = 0
                writer.settle = { _ in calls += 1; if calls == failing { throw LocalVolume.posix(EIO) } }
                XCTAssertThrowsError(try writer.execute(["push"]))
                XCTAssertEqual(try head.read() as UUID, old)
                if failing == 2 { expectRecovery(a) }
            }
            try a.execute(["push"])
            var reader = b
            reader.settle = { _ in throw LocalVolume.posix(EIO) }
            XCTAssertThrowsError(try reader.execute(["pull"]))
            XCTAssertFalse(try b.state.child("pending.json").exists())
            try assertVersion(b, 1)
            var calls = 0
            reader.settle = { _ in calls += 1; if calls == 3 { throw LocalVolume.posix(EIO) } }
            XCTAssertThrowsError(try reader.execute(["pull"]))
            expectRecovery(b)
            try assertVersion(b, 1)
            try b.execute(["pull"])
            try assertVersion(b, 2)
        }
    }

    func testDeniedAndLinkedFilesAreNamed() throws {
        try fixture { a, _ in
            let denied = a.media[0].child("denied.wav")
            try Data([1]).write(to: denied)
            try fm.setAttributes([.posixPermissions: 0], ofItemAtPath: denied.path)
            XCTAssertThrowsError(try a.execute(["push"])) {
                let message = ($0 as? Failure)?.message ?? ""
                XCTAssertTrue(message.contains("denied.wav"), message)
                XCTAssertFalse(message.contains(a.repo.path))
            }
            try fm.removeItem(at: denied)
            try fm.createSymbolicLink(at: a.media[0].child("alias"), withDestinationURL: a.local)
            XCTAssertThrowsError(try a.execute(["push"])) {
                XCTAssertTrue((($0 as? Failure)?.message ?? "").contains("alias"))
            }
        }
    }
}
