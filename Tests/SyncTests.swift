import XCTest
@testable import RBSyncCore

final class SyncTests: XCTestCase {
    func testExchange() throws {
        let root = fm.temporaryDirectory.child(UUID().uuidString)
        try root.make()
        defer { try? fm.removeItem(at: root) }
        let repo = root.child("repo")
        try repo.make()
        let a = Sync(repo: repo, local: root.child("a"), state: root.child("sa"), check: {})
        var b = Sync(repo: repo, local: root.child("b"), state: root.child("sb"), check: {})
        try a.execute(["init"])
        try a.local.make()
        let x = a.local.child("master.db"), y = b.local.child("master.db")
        let bytes = Data(repeating: 42, count: 4200000)
        try bytes.write(to: x)
        try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: x.path)
        try a.execute(["sync"])
        let first: UUID = try repo.child("HEAD.json").read()
        b.check = { throw Failure("Running") }
        XCTAssertThrowsError(try b.execute(["pull"]))
        b.check = {}
        try b.execute(["pull"])
        XCTAssertEqual(try a.scan(a.local), try b.scan(b.local))
        try Data([2]).write(to: y)
        try b.execute(["push"])
        XCTAssertThrowsError(try a.execute(["push"]))
        try a.execute(["sync"])
        XCTAssertEqual(try Data(contentsOf: x), Data([2]))
        try a.execute(["restore", first.uuidString])
        XCTAssertEqual(try Data(contentsOf: x), bytes)
        try a.execute(["push"])
        try Data([3]).write(to: y)
        XCTAssertThrowsError(try b.execute(["sync"]))
        XCTAssertEqual(try Data(contentsOf: y), Data([3]))
        let remote = repo.child("snapshots").child(first.uuidString).child("library/master.db")
        try Data([9]).write(to: remote)
        XCTAssertThrowsError(try b.execute(["restore", first.uuidString]))
        try fm.removeItem(at: remote)
        XCTAssertThrowsError(try b.execute(["restore", first.uuidString]))
        try fm.moveItem(at: repo, to: root.child("offline"))
        XCTAssertThrowsError(try b.execute(["sync"]))
        XCTAssertEqual(try Data(contentsOf: y), Data([3]))
    }
}

extension SyncTests {
    func testSharedMediaAndTraktorUpgrade() throws {
        let root = fm.temporaryDirectory.child(UUID().uuidString)
        try root.make()
        defer { try? fm.removeItem(at: root) }
        let repo = root.child("repo")
        try repo.make()
        func setup(_ name: String) throws -> Sync {
            let base = root.child(name)
            try base.make()
            let tracks = base.child("Music")
            try tracks.make()
            return Sync(repo: repo, local: base.child("rb"), state: base.child("state"), media: [tracks], check: {})
        }
        var a = try setup("a"), b = try setup("b")
        try a.local.make()
        try Data([1]).write(to: a.local.child("master.db"))
        try Data([2]).write(to: a.media[0].child("track.wav"))
        try a.execute(["init"])
        try a.execute(["push"])
        try b.execute(["pull"])
        a.traktor3 = root.child("first3")
        a.traktor4 = root.child("first4")
        b.traktor3 = root.child("other3")
        b.traktor4 = root.child("other4")
        for dir in [a.traktor3!, a.traktor4!, b.traktor3!, b.traktor4!] { try dir.make() }
        XCTAssertThrowsError(try a.execute(["push"]))
        try Data([3]).write(to: a.traktor3!.child("collection.nml"))
        try Data([4]).write(to: a.traktor4!.child("collection.nml"))
        try a.execute(["push"])
        try b.execute(["sync"])
        XCTAssertEqual(try Data(contentsOf: b.traktor3!.child("collection.nml")), Data([3]))
        XCTAssertEqual(try Data(contentsOf: b.traktor4!.child("collection.nml")), Data([4]))
        let id: UUID = try repo.child("HEAD.json").read()
        let files = try a.scan(repo.child("snapshots").child(id.uuidString))
        XCTAssertFalse(files.keys.contains { $0.hasSuffix("track.wav") })
        b.traktor3 = nil
        XCTAssertThrowsError(try b.execute(["push"]))
        XCTAssertTrue(isDJProcess("/Applications/Traktor Pro 4/Traktor.app/Contents/MacOS/Traktor"))
        XCTAssertTrue(isDJProcess("Traktor Pro 3"))
    }
}

extension SyncTests {
    func testSingleTraktorVersionAndRollback() throws {
        for version in [3, 4] {
            let root = fm.temporaryDirectory.child(UUID().uuidString)
            try root.make()
            defer { try? fm.removeItem(at: root) }
            let profile = root.child("profile")
            var engine = Sync(repo: root.child("repo"), local: root.child("rb"), state: root.child("state"), check: {})
            if version == 3 { engine.traktor3 = profile } else { engine.traktor4 = profile }
            for dir in [engine.repo, engine.local, profile] { try dir.make() }
            let collection = profile.child("collection.nml")
            try Data([1]).write(to: engine.local.child("master.db"))
            try Data([2]).write(to: collection)
            try engine.execute(["init"])
            try engine.execute(["sync"])
            let first: UUID = try engine.repo.child("HEAD.json").read()
            try Data([3]).write(to: collection)
            try engine.execute(["push"])
            try engine.execute(["restore", first.uuidString])
            XCTAssertEqual(try Data(contentsOf: collection), Data([2]))
            engine.media = [profile]
            XCTAssertThrowsError(try engine.execute(["push"]))
        }
    }
}

extension SyncTests {
    func testAutoSchedule() throws {
        var policy = AutoPublish()
        let cal = Calendar.current
        let now = try XCTUnwrap(cal.date(from: DateComponents(year: 2026, month: 1, day: 1, hour: 3)))
        policy.closed(at: now)
        XCTAssertFalse(policy.take(at: now, available: true))
        XCTAssertFalse(policy.take(at: now.addingTimeInterval(20), available: false))
        XCTAssertTrue(policy.take(at: now.addingTimeInterval(30), available: true))
        XCTAssertFalse(policy.take(at: now.addingTimeInterval(60), available: true))
        XCTAssertTrue(policy.take(at: now.addingTimeInterval(86400), available: true))
    }

    func testAutomaticConflictAndLaunch() throws {
        let root = fm.temporaryDirectory.child(UUID().uuidString)
        try root.make()
        defer { try? fm.removeItem(at: root) }
        let repo = root.child("repo")
        try repo.make()
        let a = Sync(repo: repo, local: root.child("a"), state: root.child("sa"), check: {})
        let b = Sync(repo: repo, local: root.child("b"), state: root.child("sb"), check: {})
        try a.execute(["init"])
        try a.local.make()
        let x = a.local.child("master.db"), y = b.local.child("master.db")
        try Data([1]).write(to: x)
        XCTAssertThrowsError(try a.execute(["launch"]))
        XCTAssertThrowsError(try a.execute(["automatic"]))
        try a.execute(["push"])
        try b.execute(["launch"])
        XCTAssertEqual(try Data(contentsOf: y), Data([1]))
        try Data([2]).write(to: x)
        try a.execute(["automatic"])
        try Data([3]).write(to: y)
        XCTAssertThrowsError(try b.execute(["automatic"]))
        XCTAssertThrowsError(try b.execute(["launch"]))
        XCTAssertEqual(try Data(contentsOf: y), Data([3]))
        try Data([1]).write(to: y)
        try b.execute(["launch"])
        XCTAssertEqual(try Data(contentsOf: y), Data([2]))
    }
}

extension SyncTests {
    func testDockRequests() {
        let directory = fm.temporaryDirectory
        let desktop = directory.child("RB Sync.app")
        for target in DockTarget.allCases {
            let file = directory.child(target.launcher).child("Contents/Resources/Launch.rbsync")
            XCTAssertEqual(DockTarget.request(file, beside: desktop), target)
            XCTAssertNil(DockTarget.request(file, beside: directory.child("Elsewhere/RB Sync.app")))
            XCTAssertFalse(isDJProcess(target.launcher))
        }
        XCTAssertNil(DockTarget.request(directory.child("Launch.rbsync"), beside: desktop))
    }
}

extension SyncTests {
    func fixture(_ body: (Sync, Sync) throws -> Void) throws {
        let root = fm.temporaryDirectory.child(UUID().uuidString)
        try root.make()
        defer { try? fm.removeItem(at: root) }
        let repo = root.child("repo")
        try repo.make()
        func device(_ name: String) throws -> Sync {
            let dir = root.child(name)
            try dir.make()
            return Sync(repo: repo, local: dir.child("library"), state: dir.child("state"),
                        media: [dir.child("Tracks")], report: { _ in }, check: {})
        }
        let a = try device("A"), b = try device("B")
        try a.execute(["init"])
        try a.local.make()
        try a.media[0].make()
        try writeVersion(a, 1)
        try a.execute(["push"])
        try b.execute(["pull"])
        try writeVersion(a, 2)
        try body(a, b)
    }

    func writeVersion(_ device: Sync, _ version: UInt8) throws {
        try Data([version]).write(to: device.local.child("master.db"))
        try Data([version]).write(to: device.media[0].child("song.wav"))
    }

    func assertVersion(_ device: Sync, _ version: UInt8) throws {
        XCTAssertEqual(try Data(contentsOf: device.local.child("master.db")), Data([version]))
        XCTAssertEqual(try Data(contentsOf: device.media[0].child("song.wav")), Data([version]))
    }

    func expectRecovery(_ device: Sync, command: String = "status") {
        XCTAssertThrowsError(try device.execute([command])) { error in
            XCTAssertEqual((error as? Failure)?.code, 6, String(describing: error))
        }
    }

    func testCrashAtEveryInstallBoundary() throws {
        for point in ["swapped1", "swapped2", "beforeState", "afterState"] {
            try fixture { a, b in
                try a.execute(["push"])
                var interrupted = b, count = 0
                interrupted.checkpoint = { step in
                    if step == "swapped" { count += 1 }
                    if (step == "swapped" ? step + String(count) : step) == point { throw Failure("Stop") }
                }
                XCTAssertThrowsError(try interrupted.execute(["pull"]))
                XCTAssertTrue(try b.state.child("pending.json").exists())
                expectRecovery(b, command: "launch")
                try assertVersion(b, point == "afterState" ? 2 : 1)
                XCTAssertFalse(try b.state.child("pending.json").exists())
                try b.execute(["pull"])
                try assertVersion(b, 2)
            }
        }
    }

    func testRecoveryRefusesModifiedFilesAndRunningApps() throws {
        try fixture { a, b in
            try a.execute(["push"])
            var interrupted = b
            interrupted.checkpoint = { if $0 == "swapped" { throw Failure("Stop") } }
            XCTAssertThrowsError(try interrupted.execute(["pull"]))
            var running = b
            running.check = { throw Failure("Running", 3) }
            XCTAssertThrowsError(try running.execute(["status"]))
            try Data([9]).write(to: b.media[0].child("song.wav"))
            expectRecovery(b, command: "automatic")
            XCTAssertEqual(try Data(contentsOf: b.media[0].child("song.wav")), Data([9]))
            XCTAssertTrue(try b.state.child("pending.json").exists())
        }
    }

    func testPublicationBoundaries() throws {
        for point in ["uploaded", "beforeComplete", "beforeHead", "afterHead"] {
            try fixture { a, b in
                let head = a.repo.child("HEAD.json")
                let old: UUID = try head.read()
                var interrupted = a
                interrupted.checkpoint = { if $0 == point { throw Failure("Stop") } }
                XCTAssertThrowsError(try interrupted.execute(["push"]))
                let now: UUID = try head.read()
                XCTAssertEqual(old == now, point != "afterHead")
                if point != "uploaded" { expectRecovery(a) }
                try a.execute(["push"])
                if point == "afterHead" { XCTAssertEqual(try head.read() as UUID, now) }
                try b.execute(["pull"])
                try assertVersion(b, 2)
            }
        }
    }

    func testAllocationRoundingAndOverflow() throws {
        let volume = VolumeLayout(unit: 131072, exFAT: true)
        var files = Tree()
        for i in 0..<5000 {
            files["/track-\(i)"] = Entry(mode: 420, size: 1, hash: "test")
        }
        XCTAssertEqual(try volume.cost(files), 5000 * (131072 + 4096))
        files = ["/exact": Entry(mode: 420, size: 131072, hash: "a"),
                 "/extra": Entry(mode: 420, size: 131073, hash: "b"),
                 "/empty": Entry(mode: 420, size: 0, hash: "c"),
                 "": Entry(mode: 493, size: 0, hash: nil)]
        XCTAssertEqual(try volume.cost(files), 4 * (131072 + 4096))
        files["/overflow"] = Entry(mode: 420, size: UInt64.max, hash: "d")
        XCTAssertThrowsError(try volume.cost(files))
        XCTAssertGreaterThan(try VolumeLayout.read(fm.temporaryDirectory).unit, 0)
    }

    func testExFATPreflightStopsBeforeWriting() throws {
        try fixture { gig, _ in
            var a = gig
            let disk = ExternalSSD(volume: UUID(), path: [], repository: try a.repo.child("repository.json").read())
            let old: UUID = try a.repo.child("HEAD.json").read()
            a.layout = { _ in VolumeLayout(unit: 131072, exFAT: true) }
            a.capacity = { _ in 16 * 1024 * 1024 + 128 * 1024 }
            XCTAssertThrowsError(try disk.transfer(a, ["push"], folder: a.repo)) { error in
                let message = (error as? Failure)?.message ?? ""
                XCTAssertTrue(message.contains("External SSD · exFAT"), message)
                XCTAssertTrue(message.contains("available"))
                XCTAssertFalse(message.contains(gig.repo.path))
            }
            XCTAssertFalse(ExternalSSD.interrupted(a.state))
            XCTAssertEqual(try a.repo.child("HEAD.json").read() as UUID, old)
        }
    }

    func testSSDStateWriteAndRecoveryDiagnostic() throws {
        try fixture { gig, studio in
            try gig.execute(["push"])
            var b = studio
            b.checkpoint = { if $0 == "beforeState" {
                throw NSError(domain: NSCocoaErrorDomain, code: NSFileWriteOutOfSpaceError)
            } }
            XCTAssertThrowsError(try b.execute(["pull"])) { error in
                let message = (error as? Failure)?.message ?? ""
                for part in ["Saving local state", "Cocoa", "Status"] {
                    XCTAssertTrue(message.contains(part), message)
                }
            }
            expectRecovery(studio)
            try assertVersion(studio, 1)
        }
    }

    func testNestedQuotaAndLocalSpaceDiagnostics() throws {
        try fixture { gig, studio in
            let disk = ExternalSSD(volume: UUID(), path: [], repository: try gig.repo.child("repository.json").read())
            let head = gig.repo.child("HEAD.json")
            let old: UUID = try head.read()
            var a = gig
            a.checkpoint = { point in
                if point == "ssdBlockWritten" {
                    let quota = NSError(domain: NSPOSIXErrorDomain, code: Int(EDQUOT))
                    throw NSError(domain: NSCocoaErrorDomain, code: NSFileWriteOutOfSpaceError,
                                  userInfo: [NSUnderlyingErrorKey: quota, NSFilePathErrorKey: gig.repo.path])
                }
            }
            XCTAssertThrowsError(try disk.transfer(a, ["push"], folder: a.repo)) { error in
                let message = (error as? Failure)?.message ?? ""
                for part in ["External SSD", "file #1", "EDQUOT", "free at recheck"] {
                    XCTAssertTrue(message.contains(part), message)
                }
                XCTAssertFalse(message.contains(gig.repo.path))
            }
            XCTAssertEqual(try head.read() as UUID, old)
            try disk.transfer(gig, ["resumeSSD"], folder: gig.repo)
            var b = studio
            b.checkpoint = { if $0 == "ssdBlockWritten" { throw NSError(domain: NSPOSIXErrorDomain, code: Int(ENOSPC)) } }
            XCTAssertThrowsError(try disk.transfer(b, ["pull"], folder: b.repo)) { error in
                let message = (error as? Failure)?.message ?? ""
                XCTAssertTrue(message.contains("Local staging"), message)
                XCTAssertTrue(message.contains("ENOSPC"), message)
                XCTAssertFalse(message.contains("External SSD"))
            }
            try assertVersion(studio, 1)
            try disk.transfer(studio, ["resumeSSD"], folder: studio.repo)
            try disk.transfer(studio, ["verify"], folder: studio.repo)
        }
    }

    func testSpacePreflightAndWriteFailure() throws {
        try fixture { a, b in
            let head = a.repo.child("HEAD.json")
            let old: UUID = try head.read()
            for folder in [a.state, a.repo.child("snapshots")] {
                var limited = a
                limited.capacity = { $0.path == folder.path ? 0 : UInt64.max }
                XCTAssertThrowsError(try limited.execute(["push"])) {
                    XCTAssertEqual(($0 as? Failure)?.code, 5)
                }
                XCTAssertEqual(try head.read() as UUID, old)
            }
            try a.execute(["push"])
            var limited = b
            limited.capacity = { _ in 0 }
            XCTAssertThrowsError(try limited.execute(["pull"]))
            try assertVersion(b, 1)
            for point in ["downloaded", "beforeState"] {
                var full = b
                full.checkpoint = { if $0 == point { throw NSError(domain: NSPOSIXErrorDomain, code: Int(ENOSPC)) } }
                XCTAssertThrowsError(try full.execute(["pull"])) { XCTAssertEqual(($0 as? Failure)?.code, 5) }
                if point == "beforeState" { expectRecovery(b) }
                try assertVersion(b, 1)
            }
        }
    }
}

extension SyncTests {
    func testInterruptedFirstInstallAndRestore() throws {
        try fixture { a, b in
            let first: UUID = try a.repo.child("HEAD.json").read()
            try a.execute(["push"])
            var fresh = Sync(repo: a.repo, local: a.state.child("fresh"), state: a.state.child("other"),
                             media: [a.state.child("Tracks")], check: {})
            fresh.checkpoint = { if $0 == "swapped" { throw Failure("Stop") } }
            XCTAssertThrowsError(try fresh.execute(["pull"]))
            expectRecovery(fresh)
            XCTAssertFalse(try fresh.local.exists())
            XCTAssertFalse(try fresh.media[0].exists())
            try b.execute(["pull"])
            var restore = b
            restore.checkpoint = fresh.checkpoint
            XCTAssertThrowsError(try restore.execute(["restore", first.uuidString]))
            expectRecovery(b)
            try assertVersion(b, 2)
        }
    }

    func testForeignLockAndUnpublishedComplete() throws {
        try fixture { a, b in
            var interrupted = a
            interrupted.checkpoint = { if $0 == "beforeHead" { throw Failure("Stop") } }
            XCTAssertThrowsError(try interrupted.execute(["push"]))
            let lock = a.repo.child("publish.lock")
            try lock.make()
            let foreign = lock.child(UUID().uuidString)
            try foreign.make()
            expectRecovery(a)
            XCTAssertTrue(try foreign.exists())
            let head: UUID = try a.repo.child("HEAD.json").read()
            let ids = try fm.contentsOfDirectory(atPath: a.repo.child("snapshots").path)
            let orphan = try XCTUnwrap(ids.first { $0 != head.uuidString })
            XCTAssertThrowsError(try b.execute(["restore", orphan]))
            try assertVersion(b, 1)
        }
    }

    func testLostMountDuringDownload() throws {
        try fixture { a, b in
            try a.execute(["push"])
            var interrupted = b
            let offline = a.repo.deletingLastPathComponent().child("unmounted")
            interrupted.checkpoint = { if $0 == "downloaded" { try fm.moveItem(at: b.repo, to: offline) } }
            XCTAssertThrowsError(try interrupted.execute(["pull"]))
            try assertVersion(b, 1)
            try fm.moveItem(at: offline, to: b.repo)
            try b.execute(["pull"])
            try assertVersion(b, 2)
        }
    }
}

extension SyncTests {
    func testOwnLockSurvivesDisconnectUntilRecovery() throws {
        try fixture { a, b in
            var interrupted = a
            let offline = a.repo.deletingLastPathComponent().child("unmounted")
            interrupted.checkpoint = { if $0 == "afterHead" { try fm.moveItem(at: a.repo, to: offline) } }
            XCTAssertThrowsError(try interrupted.execute(["push"]))
            XCTAssertTrue(try offline.child("publish.lock").exists())
            try fm.moveItem(at: offline, to: a.repo)
            expectRecovery(a)
            XCTAssertFalse(try a.repo.child("publish.lock").exists())
            try b.execute(["pull"])
            try assertVersion(b, 2)
        }
    }

    func testSharedVolumeBudgetAndQuota() throws {
        try fixture { a, _ in
            var limited = a
            // Either copy fits on its own. Both together exceed one filesystem's budget.
            limited.layout = { _ in VolumeLayout(unit: 4096, exFAT: false) }
            limited.capacity = { _ in 16 * 1024 * 1024 + 46000 }
            XCTAssertThrowsError(try limited.execute(["push"])) {
                XCTAssertEqual(($0 as? Failure)?.code, 5)
            }
            let old: UUID = try a.repo.child("HEAD.json").read()
            var quota = a
            quota.checkpoint = { if $0 == "uploaded" { throw NSError(domain: NSPOSIXErrorDomain, code: Int(EDQUOT)) } }
            XCTAssertThrowsError(try quota.execute(["push"])) {
                XCTAssertEqual(($0 as? Failure)?.code, 5)
            }
            XCTAssertEqual(try a.repo.child("HEAD.json").read() as UUID, old)
            try assertVersion(a, 2)
        }
    }
}

extension SyncTests {
    func testShareSynthesizedPermissions() throws {
        try fixture { a, b in
            var sender = a
            sender.translatesPermissions = { _ in true }
            let db = a.local.child("master.db")
            try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: db.path)
            let snapshots = a.repo.child("snapshots")
            sender.checkpoint = { step in
                guard step == "uploaded" else { return }
                for name in try fm.contentsOfDirectory(atPath: snapshots.path) {
                    let dir = snapshots.child(name)
                    let remote = dir.child("library/master.db")
                    if try !dir.child("COMPLETE").exists(), try remote.exists() {
                        try fm.setAttributes([.posixPermissions: 0o777], ofItemAtPath: remote.path)
                    }
                }
            }
            try sender.execute(["push"])
            var receiver = b
            receiver.translatesPermissions = { _ in true }
            try receiver.execute(["pull"])
            XCTAssertEqual(try b.scan(b.local), try a.scan(a.local))
            try assertVersion(b, 2)
            let id: UUID = try a.repo.child("HEAD.json").read()
            let remote = snapshots.child(id.uuidString).child("library/master.db")
            try Data([9]).write(to: remote)
            XCTAssertThrowsError(try receiver.execute(["restore", id.uuidString]))
            try assertVersion(b, 2)
        }
    }
}

extension SyncTests {
    func testDeltaRoundTripAndPeerConfirmation() throws {
        try fixture { first, second in
            var a = first, b = second
            var output = ""
            a.report = { output = $0 }
            b.report = { output = $0 }
            let head = a.repo.child("HEAD.json")
            let old: UUID = try head.read()
            try Data([1]).write(to: a.media[0].child("song.wav"))
            let inode = try fm.attributesOfItem(atPath: b.media[0].path)[.systemFileNumber] as? NSNumber
            try a.execute(["push"])
            XCTAssertTrue(output.contains("1 uploaded · 1 reused"), output)
            let current: UUID = try head.read()
            let folder = a.repo.child("snapshots").child(current.uuidString)
            XCTAssertFalse(try folder.child("media").exists())
            try a.execute(["status"])
            XCTAssertTrue(output.contains("older or different snapshot"), output)
            try b.execute(["pull"])
            XCTAssertTrue(output.contains("1 downloaded · 1 reused"), output)
            XCTAssertEqual(try fm.attributesOfItem(atPath: b.media[0].path)[.systemFileNumber] as? NSNumber, inode)
            try b.execute(["verify"])
            try a.execute(["verify"])
            XCTAssertEqual(output.components(separatedBy: "local + NAS verified").count, 3, output)
            try Data([8]).write(to: b.media[0].child("song.wav"))
            XCTAssertThrowsError(try b.execute(["verify"]))
            try a.execute(["status"])
            XCTAssertTrue(output.contains("local differences"), output)
            try b.execute(["restore", old.uuidString])
            try assertVersion(b, 1)
            try b.execute(["restore", current.uuidString])
            XCTAssertEqual(try b.scan(b.local), try a.scan(a.local))
            try Data([9]).write(to: a.repo.child("snapshots").child(old.uuidString).child("media/Tracks/song.wav"))
            XCTAssertThrowsError(try b.execute(["verify"]))
            try a.execute(["status"])
            XCTAssertTrue(output.contains("NAS check failed"), output)
            XCTAssertThrowsError(try b.execute(["restore", current.uuidString]))
            XCTAssertEqual(try b.scan(b.media[0]), try a.scan(a.media[0]))
        }
    }

    func testRenameAndSkippedGenerations() throws {
        try fixture { a, b in
            try a.execute(["push"])
            let prior: UUID = try a.repo.child("HEAD.json").read()
            let music = a.media[0]
            try fm.moveItem(at: music.child("song.wav"), to: music.child("mix.wav"))
            try a.execute(["push"])
            let renamed: UUID = try a.repo.child("HEAD.json").read()
            let snapshot: Snapshot = try a.repo.child("snapshots").child(renamed.uuidString).child("manifest.json").read()
            XCTAssertEqual(snapshot.origins?["media/Tracks/mix.wav"]?.snapshot, prior)
            try Data([7]).write(to: a.local.child("master.db"))
            try a.execute(["push"])
            try b.execute(["pull"])
            XCTAssertEqual(try b.scan(b.media[0]), try a.scan(music))
            try fm.removeItem(at: music.child("mix.wav"))
            try a.execute(["push"])
            try b.execute(["pull"])
            XCTAssertFalse(try b.media[0].child("mix.wav").exists())
            try b.execute(["restore", renamed.uuidString])
            XCTAssertEqual(try Data(contentsOf: b.media[0].child("mix.wav")), Data([2]))
        }
    }
}

extension SyncTests {
    func testDeltaInterruptedWithUntouchedMedia() throws {
        try fixture { a, b in
            try Data([1]).write(to: a.media[0].child("song.wav"))
            try a.execute(["push"])
            var interrupted = b
            interrupted.checkpoint = { if $0 == "swapped" { throw Failure("Stop") } }
            XCTAssertThrowsError(try interrupted.execute(["pull"]))
            expectRecovery(b)
            try assertVersion(b, 1)
            try b.execute(["pull"])
            XCTAssertEqual(try b.scan(b.local), try a.scan(a.local))
            try b.execute(["verify"])
        }
    }

    func testLegacySnapshotUpgradeAndMissingOrigin() throws {
        try fixture { a, b in
            let id: UUID = try a.repo.child("HEAD.json").read()
            let folder = a.repo.child("snapshots").child(id.uuidString)
            let url = folder.child("manifest.json")
            var legacy: Snapshot = try url.read()
            legacy.digest = nil
            try url.save(legacy)
            try b.execute(["verify"])
            try Data([1]).write(to: a.media[0].child("song.wav"))
            try a.execute(["push"])
            try b.execute(["pull"])
            try b.execute(["restore", id.uuidString])
            try assertVersion(b, 1)
            try fm.removeItem(at: folder.child("COMPLETE"))
            XCTAssertThrowsError(try a.execute(["verify"]))
            try Data([7]).write(to: a.local.child("master.db"))
            XCTAssertThrowsError(try a.execute(["push"]))
        }
    }
}

extension SyncTests {
    func testQuickLaunchInvalidation() throws {
        try fixture { _, second in
            var b = second
            var message = ""
            b.report = { message = $0 }
            b.replayChanges = { _, _ in [] }
            try b.execute(["launch"])
            XCTAssertTrue(message.contains("2 cached"), message)
            let song = b.media[0].child("song.wav")
            b.replayChanges = { _, _ in [song.path] }
            try b.execute(["launch"])
            XCTAssertTrue(message.contains("1 cached"), message)
            b.replayChanges = { _, _ in nil }
            try b.execute(["launch"])
            XCTAssertTrue(message.contains("0 cached"), message)
            try Data([0]).write(to: b.state.child("quick-v1.json"))
            b.replayChanges = { _, _ in [] }
            try b.execute(["launch"])
            XCTAssertTrue(message.contains("0 cached"), message)
            let time = try fm.attributesOfItem(atPath: song.path)[.modificationDate] as! Date
            try Data([3]).write(to: song)
            try fm.setAttributes([.modificationDate: time], ofItemAtPath: song.path)
            try b.execute(["launch"])
            XCTAssertEqual(message, "Local changes pending")
            XCTAssertThrowsError(try b.execute(["verify"]))
        }
    }

    func testNewHeadSkipsQuickScan() throws {
        try fixture { a, second in
            var b = second
            b.replayChanges = { _, _ in XCTFail("Unexpected cache lookup"); return [] }
            try b.execute(["verify"])
            try a.execute(["push"])
            try b.execute(["launch"])
            try assertVersion(b, 2)
        }
    }
}

extension SyncTests {
    func testSMBEndpointStripsSecrets() throws {
        var parts = URLComponents()
        parts.scheme = "smb"
        parts.host = "NAS.invalid"
        parts.path = "/DJ Music"
        parts.user = "example"
        parts.password = UUID().uuidString
        parts.query = "private"
        let url = try XCTUnwrap(SMBShare.endpoint(try XCTUnwrap(parts.url)))
        XCTAssertNil(url.user)
        XCTAssertNil(url.password)
        XCTAssertNil(url.query)
        XCTAssertEqual(url.host, "nas.invalid")
        XCTAssertEqual(url.lastPathComponent, "DJ Music")
    }

    func testSMBRemountAndWrongRepository() throws {
        try fixture { a, _ in
            let id: UUID = try a.repo.child("repository.json").read()
            var parts = URLComponents()
            parts.scheme = "smb"
            parts.host = "nas.invalid"
            parts.path = "/Music"
            let server = try XCTUnwrap(parts.url)
            let share = SMBShare(server: server, components: ["repo"], identity: id)
            let old = a.repo.deletingLastPathComponent()
            let new = old.child("Music-1")
            try new.make()
            XCTAssertNil(try share.resolve(volumes: []) { _ in server })
            XCTAssertNil(try share.resolve(volumes: [old]) { _ in nil })
            try fm.moveItem(at: a.repo, to: new.child("repo"))
            let result = try share.resolve(volumes: [old, new]) { $0 == new ? server : nil }
            XCTAssertEqual(result?.path, new.child("repo").path)
            try new.child("repo/repository.json").save(UUID())
            XCTAssertThrowsError(try share.resolve(volumes: [new]) { _ in server })
            let invalid = SMBShare(server: server, components: [".."], identity: id)
            XCTAssertThrowsError(try invalid.resolve(volumes: [new]) { _ in server })
        }
    }

    func testOfflineLaunchGuards() throws {
        try fixture { a, b in
            let id: UUID = try a.repo.child("repository.json").read()
            let state = b.state.child("state.json")
            let before = try Data(contentsOf: state)
            try fm.moveItem(at: a.repo, to: a.repo.deletingLastPathComponent().child("detached"))
            try b.checkOffline(repository: id)
            XCTAssertThrowsError(try b.checkOffline(repository: UUID()))
            let journal = b.state.child("pending.json")
            try Data().write(to: journal)
            XCTAssertThrowsError(try b.checkOffline(repository: id))
            try fm.removeItem(at: journal)
            try fm.removeItem(at: b.media[0].child("song.wav"))
            XCTAssertThrowsError(try b.checkOffline(repository: id))
            XCTAssertEqual(try Data(contentsOf: state), before)
        }
    }
}

extension SyncTests {
    func testReconnectRequiresValidatedMount() throws {
        let volume = fm.temporaryDirectory
        let config = SMBShare(server: volume, components: [], identity: nil)
        var requests = 0
        func request() { requests += 1 }
        XCTAssertNil(try config.reconnect(mount: false, lookup: { nil }, request: request))
        XCTAssertEqual(requests, 0)
        XCTAssertEqual(try config.reconnect(mount: true, lookup: { requests == 1 ? volume : nil }, request: request), volume)
        XCTAssertEqual(requests, 1)
        XCTAssertNil(try config.reconnect(mount: true, lookup: { nil }, request: request))
        XCTAssertEqual(requests, 2)
        XCTAssertNil(try config.reconnect(mount: true, lookup: { throw POSIXError(.ENETDOWN) }, request: request))
        XCTAssertThrowsError(try config.reconnect(mount: true, lookup: { throw POSIXError(.EACCES) }, request: request))
        XCTAssertEqual(requests, 2)
    }
}

private final class FakeDrive: ObjectStore {
    var values = [String: Data]()
    var beforeCreate: ((String) throws -> Void)?
    func allocate() -> String { UUID().uuidString }
    func read(_ key: String) -> Data? { values[key] }
    func create(_ key: String, data: Data) throws {
        try beforeCreate?(key)
        guard values[key] == nil else { throw Failure("Already claimed", 4) }
        values[key] = data
    }
}

extension SyncTests {
    private func cloudPair(_ body: (FakeDrive, CloudStorage, Sync, Sync) throws -> Void) throws {
        let temp = fm.temporaryDirectory.child(UUID().uuidString)
        try temp.make()
        defer { try? fm.removeItem(at: temp) }
        func device(_ name: String) throws -> Sync {
            let folder = temp.child(name)
            try folder.make()
            return Sync(repo: folder.child("unused"), local: folder.child("library"), state: folder.child("state"),
                        media: [folder.child("Tracks")], report: { _ in }, check: {})
        }
        let a = try device("a"), b = try device("b")
        try a.local.make()
        try a.media[0].make()
        try writeVersion(a, 1)
        let store = FakeDrive()
        let root = try CloudStorage.initialize(store)
        XCTAssertTrue(try CloudStorage.validRoot(store, root))
        let provider = CloudStorage(store: store, root: root)
        try provider.execute(a, ["push"])
        try provider.execute(b, ["pull"])
        try assertVersion(b, 1)
        try body(store, provider, a, b)
    }

    func testCloudHistoryDeltaAndRestore() throws {
        try cloudPair { store, provider, a, b in
            let first: State = try a.state.child("state.json").read()
            let count = store.values.count
            try provider.execute(b, ["launch"])
            XCTAssertEqual(store.values.count, count)
            try Data([2]).write(to: a.local.child("master.db"))
            try provider.execute(a, ["push"])
            XCTAssertEqual(store.values.count - count, 3)
            try provider.execute(b, ["pull"])
            try provider.execute(b, ["verify"])
            XCTAssertEqual(try Data(contentsOf: b.local.child("master.db")), Data([2]))
            try provider.execute(b, ["restore", try XCTUnwrap(first.base).uuidString])
            try assertVersion(b, 1)
        }
    }

    func testCloudRejectsCorruptPayload() throws {
        try cloudPair { store, provider, a, b in
            try writeVersion(a, 2)
            try provider.execute(a, ["push"])
            let object = try XCTUnwrap(store.values.first { $0.value == Data([2]) }?.key)
            store.values[object] = Data([9])
            XCTAssertThrowsError(try provider.execute(b, ["pull"]))
            XCTAssertThrowsError(try provider.execute(a, ["verify"]))
            try assertVersion(b, 1)
        }
    }

    func testCloudInterruptedAndConflictingPush() throws {
        try cloudPair { store, provider, a, b in
            try writeVersion(a, 2)
            store.beforeCreate = { _ in throw Failure("Disconnected") }
            XCTAssertThrowsError(try provider.execute(a, ["push"]))
            store.beforeCreate = nil
            try provider.execute(b, ["verify"])
            try writeVersion(b, 3)
            try provider.execute(b, ["push"])
            XCTAssertThrowsError(try provider.execute(a, ["push"]))
            try assertVersion(a, 2)
            try assertVersion(b, 3)
        }
    }

    func testDriveRequests() throws {
        let data = Data([1, 2, 3])
        let google = DriveAPI(.google) { "synthetic" }
        google.send = { request in
            XCTAssertEqual(request.url?.host, "www.googleapis.com")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer synthetic")
            if request.url?.path.hasSuffix("generateIds") == true { return Response(200, Data(#"{"ids":["test"]}"#.utf8)) }
            XCTAssertEqual(request.httpMethod, "POST")
            return Response(409)
        }
        XCTAssertEqual(try google.allocate(), "test")
        XCTAssertThrowsError(try google.create("test", data: data))
        let ms = DriveAPI(.microsoft) { "synthetic" }
        ms.send = { request in
            if request.url?.host == "graph.microsoft.com" {
                if request.httpMethod == "GET" { return Response(302, location: URL(string: "https://example.invalid/content")) }
                XCTAssertTrue(String(decoding: request.httpBody ?? Data(), as: UTF8.self).contains("fail"))
                return Response(200, Data(#"{"uploadUrl":"https://example.invalid/upload"}"#.utf8))
            }
            XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"))
            if request.httpMethod == "GET" { return Response(200, data) }
            XCTAssertEqual(request.value(forHTTPHeaderField: "Content-Range"), "bytes 0-2/3")
            return Response(201, Data(#"{"name":"test.bin"}"#.utf8))
        }
        try ms.create("test", data: data)
        XCTAssertEqual(try ms.read("test"), data)
        XCTAssertThrowsError(try ms.read("../invalid"))
    }
}

extension SyncTests {
    func testConcurrentCloudSlotClaim() throws {
        try cloudPair { store, provider, a, b in
            try writeVersion(a, 2)
            try writeVersion(b, 3)
            let key = try XCTUnwrap(store.values.first { _, bytes in
                guard let json = try? JSONSerialization.jsonObject(with: bytes) as? [String: Any] else { return false }
                return json["repository"] != nil && json["version"] == nil
            }?.key)
            let contender = CloudStorage(store: store, root: key)
            var competing = a
            competing.checkpoint = { point in
                if point == "beforeHead" { try contender.execute(b, ["push"]) }
            }
            XCTAssertThrowsError(try provider.execute(competing, ["push"]))
            try provider.execute(b, ["verify"])
            try assertVersion(a, 2)
            try assertVersion(b, 3)
            XCTAssertThrowsError(try provider.execute(a, ["status"]))
            XCTAssertThrowsError(try provider.execute(a, ["push"]))
        }
    }
}

extension SyncTests {
    func testCloudResumesVerifiedBlocksAndDetectsTruncation() throws {
        try cloudPair { store, provider, a, b in
            let bytes = Data(repeating: 7, count: 5 * 1024 * 1024 + 17)
            try bytes.write(to: a.media[0].child("song.wav"))
            let before = store.values.count
            store.beforeCreate = { [weak store] _ in
                if store?.values.count == before + 1 { throw Failure("Connection lost") }
            }
            XCTAssertThrowsError(try provider.execute(a, ["push"]))
            store.beforeCreate = nil
            try provider.execute(a, ["push"])
            XCTAssertEqual(store.values.count - before, 4)
            try provider.execute(b, ["pull"])
            XCTAssertEqual(try Data(contentsOf: b.media[0].child("song.wav")), bytes)
            let slot: String = try a.state.child("last-slot.json").read()
            store.values.removeValue(forKey: slot)
            XCTAssertThrowsError(try provider.execute(a, ["launch"]))
            XCTAssertThrowsError(try provider.execute(b, ["status"]))
        }
    }
}

extension SyncTests {
    func testProviderRoundTripsWithSyntheticHTTP() throws {
        for drive in Drive.allCases {
            var storage = [String: Data]()
            let api = DriveAPI(drive) { "test" }
            api.send = { request in
                let url = try XCTUnwrap(request.url)
                if url.lastPathComponent == "generateIds" {
                    let keys = (0..<32).map { _ in UUID().uuidString }
                    return Response(200, try JSONEncoder().encode(["ids": keys]))
                }
                if request.httpMethod == "GET" {
                    let key = drive == .google ? url.lastPathComponent :
                        String(url.deletingLastPathComponent().lastPathComponent.dropLast(5))
                    return storage[key].map { Response(200, $0) } ?? Response(404)
                }
                let body = try XCTUnwrap(request.httpBody)
                if drive == .google {
                    let type = try XCTUnwrap(request.value(forHTTPHeaderField: "Content-Type"))
                    let boundary = try XCTUnwrap(type.split(separator: "=").last)
                    let separator = Data("\r\n\r\n".utf8)
                    let start = try XCTUnwrap(body.range(of: separator)).upperBound
                    let end = try XCTUnwrap(body.range(of: Data("\r\n--".utf8))).lowerBound
                    let meta = try XCTUnwrap(JSONSerialization.jsonObject(with: body[start..<end]) as? [String: Any])
                    let key = try XCTUnwrap(meta["id"] as? String)
                    XCTAssertEqual(meta["parents"] as? [String], ["appDataFolder"])
                    guard storage[key] == nil else { return Response(409) }
                    let dataStart = try XCTUnwrap(body.range(of: separator, in: end..<body.count)).upperBound
                    let dataEnd = body.count - Data("\r\n--\(boundary)--\r\n".utf8).count
                    storage[key] = body.subdata(in: dataStart..<dataEnd)
                    return Response(200, try JSONEncoder().encode(["id": key]))
                }
                if request.httpMethod == "POST" {
                    let file = String(url.deletingLastPathComponent().lastPathComponent.dropLast())
                    return Response(200, try JSONEncoder().encode(["uploadUrl": "https://example.invalid/" + file]))
                }
                let key = url.deletingPathExtension().lastPathComponent
                guard storage[key] == nil else { return Response(409) }
                storage[key] = body
                return Response(201, try JSONEncoder().encode(["name": url.lastPathComponent]))
            }
            let root = try CloudStorage.initialize(api)
            let provider = CloudStorage(store: api, root: root)
            let temp = fm.temporaryDirectory.child(UUID().uuidString)
            try temp.make()
            defer { try? fm.removeItem(at: temp) }
            let a = Sync(repo: temp, local: temp.child("source"), state: temp.child("first"), check: {})
            let b = Sync(repo: temp, local: temp.child("destination"), state: temp.child("second"), check: {})
            try a.local.make()
            let data = Data([0, 1, 2, 255])
            try data.write(to: a.local.child("master.db"))
            try provider.execute(a, ["push"])
            try provider.execute(b, ["pull"])
            try provider.execute(b, ["verify"])
            XCTAssertEqual(try Data(contentsOf: b.local.child("master.db")), data)
            XCTAssertThrowsError(try api.create(root, data: data))
        }
    }
}

extension SyncTests {
    func testRcloneOnlyAcceptsNamedRemotes() {
        for name in ["", "-v", ":local:", "remote:folder", "../other", "x,token=y", "x\ny"] {
            XCTAssertFalse(RcloneStore.validRemote(name))
        }
        XCTAssertTrue(RcloneStore.validRemote("Music Backup-1"))
    }

    func testRcloneIsolatedLocalRemote() throws {
        guard ["/opt/homebrew/bin/rclone", "/usr/local/bin/rclone"].contains(where: fm.isExecutableFile(atPath:))
        else { throw XCTSkip("Install rclone to run the local backend test.") }
        let done = expectation(description: "rclone integration")
        DispatchQueue.global().async {
            defer { done.fulfill() }
            do {
                let temp = fm.temporaryDirectory.child(UUID().uuidString)
                try temp.make()
                defer { try? fm.removeItem(at: temp) }
                let config = temp.child("rclone.conf")
                try Data("[fixture]\ntype = local\n".utf8).write(to: config)
                let runner = RcloneRunner(config: config, workingDirectory: temp)
                XCTAssertEqual(try runner.remotes(), ["fixture"])
                let account = try RcloneAccount.connect("fixture", code: "", runner: runner)
                let second = try RcloneAccount.connect("fixture", code: account.root, runner: runner)
                let a = Sync(repo: temp, local: temp.child("A"), state: temp.child("sa"), check: {})
                let b = Sync(repo: temp, local: temp.child("B"), state: temp.child("sb"), check: {})
                try a.local.make()
                let testFile = a.local.child("master.db")
                try Data([1]).write(to: testFile)
                try account.execute(a, ["push"], runner: runner)
                let first: State = try a.state.child("state.json").read()
                try second.execute(b, ["pull"], runner: runner)
                try second.execute(b, ["verify"], runner: runner)
                XCTAssertThrowsError(try second.execute(b, ["automatic"], runner: runner))
                try Data([2]).write(to: testFile)
                try account.execute(a, ["push"], runner: runner)
                try second.execute(b, ["launch"], runner: runner)
                XCTAssertEqual(try Data(contentsOf: b.local.child("master.db")), Data([2]))
                try second.execute(b, ["restore", try XCTUnwrap(first.base).uuidString], runner: runner)
                XCTAssertEqual(try Data(contentsOf: b.local.child("master.db")), Data([1]))
                let versions = temp.child("RB-Sync").child(account.root).child("versions")
                let slot: String = try a.state.child("last-slot.json").read()
                let clash = versions.child(slot + "." + String(repeating: "f", count: 64) + ".bin")
                try Data([3]).write(to: clash)
                XCTAssertThrowsError(try account.execute(a, ["push"], runner: runner))
                XCTAssertTrue(try clash.exists())
            } catch { XCTFail("Isolated rclone test: " + ((error as? Failure)?.message ?? error.localizedDescription)) }
        }
        wait(for: [done], timeout: 120)
    }
}

extension SyncTests {
    func testManagedRcloneCreateAndJoin() throws {
        guard ["/opt/homebrew/bin/rclone", "/usr/local/bin/rclone"].contains(where: fm.isExecutableFile(atPath:))
        else { throw XCTSkip("Requires rclone") }
        let done = expectation(description: "Native setup")
        DispatchQueue.global().async {
            defer { done.fulfill() }
            do {
                let root = fm.temporaryDirectory.child(UUID().uuidString)
                try root.make()
                defer { try? fm.removeItem(at: root) }
                let folder = root.child("Synthetic Music"), config = root.child("Config")
                try folder.make()
                let a = try RcloneAccount.configure(.alias, name: "DJ Music", code: "", folder: folder, settings: config)
                let b = try RcloneAccount.configure(.alias, name: "Second", code: a.root, folder: folder, settings: config)
                XCTAssertEqual(a.root, b.root)
                let file = try XCTUnwrap(a.configuration(in: config))
                XCTAssertNotEqual(file, b.configuration(in: config))
                XCTAssertEqual(try fm.attributesOfItem(atPath: file.path)[.posixPermissions] as? Int, 0o600)
                XCTAssertThrowsError(try RcloneAccount.configure(.alias, name: "-v", code: "", folder: folder, settings: config))
                XCTAssertThrowsError(try RcloneAccount.configure(.alias, name: "Third", code: "s_missing", folder: folder, settings: config))
                XCTAssertEqual(try fm.contentsOfDirectory(atPath: config.path).count, 2)
            } catch { XCTFail((error as? Failure)?.message ?? error.localizedDescription) }
        }
        wait(for: [done], timeout: 90)
    }
}

extension SyncTests {
    func testSSDResumeFirstPublishAndConfirmedRestore() throws {
        try fixture { gig, studio in
            let folder = gig.repo.deletingLastPathComponent().child("SSD")
            try folder.make()
            let disk = ExternalSSD(volume: UUID(), path: ["SSD"], repository: UUID())
            try Sync.initializeRepository(folder, identifier: disk.repository)
            func endpoint(_ source: Sync) -> Sync {
                Sync(repo: source.repo, local: source.local, state: source.state.child(disk.directory),
                     media: source.media, report: { _ in }, check: {})
            }
            var a = endpoint(gig), b = endpoint(studio)
            a.checkpoint = { if $0 == "ssdBlockWritten" { throw Failure("Simulated unplug") } }
            XCTAssertThrowsError(try disk.transfer(a, ["push"], folder: folder))
            let head = folder.child("HEAD.json")
            XCTAssertNil(try head.read() as UUID?)
            try disk.transfer(endpoint(gig), ["onMount"], folder: folder)
            let first: UUID = try head.read()
            b.checkpoint = a.checkpoint
            XCTAssertThrowsError(try disk.transfer(b, ["restore", first.uuidString], folder: folder))
            XCTAssertTrue(ExternalSSD.interrupted(b.state))
            try assertVersion(studio, 1)
            try disk.transfer(endpoint(studio), ["onMount"], folder: folder)
            try assertVersion(studio, 2)
            try writeVersion(studio, 3)
            XCTAssertThrowsError(try disk.transfer(b, ["push"], folder: folder))
            try writeVersion(gig, 4)
            try disk.transfer(endpoint(gig), ["push"], folder: folder)
            XCTAssertThrowsError(try disk.transfer(endpoint(studio), ["onMount"], folder: folder))
            try assertVersion(studio, 3)
            try disk.transfer(endpoint(studio), ["forgetSSD"], folder: folder)
            XCTAssertFalse(ExternalSSD.interrupted(b.state))
            try disk.transfer(endpoint(gig), ["verify"], folder: folder)
        }
    }

    func testSSDResumeDeltaAndPullAfterDisconnect() throws {
        try fixture { gig, studio in
            let repo = gig.repo
            let disk = ExternalSSD(volume: UUID(), path: [], repository: try repo.child("repository.json").read())
            let head: UUID = try repo.child("HEAD.json").read()
            let bytes = Data(repeating: 42, count: 4 * 1024 * 1024 + 17)
            let song = gig.media[0].child("song.wav")
            try bytes.write(to: song)
            try Data([1]).write(to: gig.local.child("master.db"))
            let remounted = repo.deletingLastPathComponent().child("Reconnected")
            var writer = gig, blocks = 0
            writer.checkpoint = { event in
                if event == "ssdBlockWritten" {
                    blocks += 1
                    if blocks == 3 {
                        try fm.moveItem(at: repo, to: remounted)
                        throw Failure("Simulated unplug")
                    }
                }
            }
            XCTAssertThrowsError(try disk.transfer(writer, ["push"], folder: repo))
            XCTAssertEqual(blocks, 3)
            XCTAssertEqual(try remounted.child("HEAD.json").read() as UUID, head)
            let job: SSDJob = try gig.state.child("ssd-transfer.json").read()
            let partial = remounted.child(".RB-Partial-" + job.snapshot.uuidString).child("media/Tracks/song.wav")
            let handle = try FileHandle(forWritingTo: partial)
            try handle.write(contentsOf: Data([0]))
            try handle.close()
            let wrong = ExternalSSD(volume: UUID(), path: [], repository: disk.repository)
            XCTAssertThrowsError(try wrong.transfer(gig, ["onMount"], folder: remounted))
            try Data([3]).write(to: song)
            XCTAssertThrowsError(try disk.transfer(gig, ["onMount"], folder: remounted))
            try bytes.write(to: song)
            var resumed = gig, reused = 0, written = 0
            resumed.checkpoint = { event in
                if event == "ssdBlockReused" { reused += 1 }
                if event == "ssdBlockWritten" { written += 1 }
            }
            try disk.transfer(resumed, ["onMount"], folder: remounted)
            XCTAssertEqual(reused, 2)
            XCTAssertEqual(written, 3)
            XCTAssertFalse(ExternalSSD.interrupted(gig.state))
            var reader = studio
            blocks = 0
            reader.checkpoint = { event in
                if event == "ssdBlockWritten" {
                    blocks += 1
                    if blocks == 2 { throw Failure("Simulated power loss") }
                }
            }
            XCTAssertThrowsError(try disk.transfer(reader, ["pull"], folder: remounted))
            try assertVersion(studio, 1)
            reader.checkpoint = resumed.checkpoint
            reused = 0
            try disk.transfer(reader, ["onMount"], folder: remounted)
            XCTAssertEqual(reused, 2)
            XCTAssertEqual(try Data(contentsOf: studio.media[0].child("song.wav")), bytes)
            XCTAssertFalse(ExternalSSD.interrupted(studio.state))
            try disk.transfer(studio, ["verify"], folder: remounted)
        }
    }

    func testSSDIdentityAndRemount() throws {
        try fixture { a, _ in
            let root = a.repo.deletingLastPathComponent()
            let volume = UUID()
            let ssd = ExternalSSD(volume: volume, path: ["repo"], repository: try a.repo.child("repository.json").read())
            XCTAssertThrowsError(try ssd.resolve([root]) { _ in UUID() })
            XCTAssertThrowsError(try ssd.resolve([root, root]) { _ in volume })
            let other = root.child("Remounted-1")
            try other.make()
            try fm.moveItem(at: a.repo, to: other.child("repo"))
            let result = try ssd.resolve([root, other]) { $0 == root ? nil : volume }
            XCTAssertEqual(result.folder.path, other.child("repo").path)
            try other.child("repo/repository.json").save(UUID())
            XCTAssertThrowsError(try ssd.resolve([other]) { _ in volume })
            XCTAssertThrowsError(try ssd.resolve([]) { _ in volume })
            XCTAssertFalse(fm.fileExists(atPath: a.repo.path))
        }
    }

    func testSSDImportPreservesStudioAndNAS() throws {
        try fixture { gig, studio in
            let folder = gig.repo.deletingLastPathComponent().child("SSD")
            try folder.make()
            try Sync.initializeRepository(folder, identifier: UUID())
            let ssd = ExternalSSD(volume: UUID(), path: ["SSD"], repository: try folder.child("repository.json").read())
            let nasState = try Data(contentsOf: studio.state.child("state.json"))
            func endpoint(_ source: Sync) -> Sync {
                Sync(repo: source.repo, local: source.local, state: source.state.child(ssd.directory),
                     media: source.media, report: { _ in }, check: {})
            }
            let a = endpoint(gig), b = endpoint(studio)
            XCTAssertThrowsError(try ssd.transfer(a, ["onMount"], folder: folder))
            try ssd.transfer(a, ["push"], folder: folder)
            let id: UUID = try folder.child("HEAD.json").read()
            XCTAssertThrowsError(try ssd.transfer(b, ["pull"], folder: folder))
            try assertVersion(studio, 1)
            try ssd.transfer(b, ["restore", id.uuidString], folder: folder)
            try assertVersion(studio, 2)
            let backups = try fm.contentsOfDirectory(at: studio.local.deletingLastPathComponent(),
                includingPropertiesForKeys: nil).filter { $0.lastPathComponent.hasPrefix("RB-Backup-") }
            XCTAssertEqual(backups.count, 2)
            for url in backups {
                let name = url.lastPathComponent.hasSuffix("-0") ? "song.wav" : "master.db"
                XCTAssertEqual(try Data(contentsOf: url.child(name)), Data([1]))
            }
            var output = ""
            var reporting = b
            reporting.report = { output = $0 }
            try ssd.transfer(reporting, ["verify"], folder: folder)
            XCTAssertTrue(output.contains("local + SSD verified"), output)
            XCTAssertFalse(output.contains("NAS"), output)
            try writeVersion(studio, 3)
            try ssd.transfer(b, ["onMount"], folder: folder)
            try ssd.transfer(a, ["onMount"], folder: folder)
            try assertVersion(gig, 3)
            XCTAssertEqual(try Data(contentsOf: studio.state.child("state.json")), nasState)
            try writeVersion(studio, 4)
            try writeVersion(gig, 5)
            try ssd.transfer(b, ["push"], folder: folder)
            XCTAssertThrowsError(try ssd.transfer(a, ["onMount"], folder: folder))
            try assertVersion(gig, 5)
        }
    }

    func testSSDRejectsNonemptySetupAndPendingRecovery() throws {
        try fixture { a, _ in
            XCTAssertThrowsError(try Sync.initializeRepository(a.repo, identifier: UUID()))
            let ssd = ExternalSSD(volume: UUID(), path: ["repo"], repository: try a.repo.child("repository.json").read())
            let journal = a.state.child("pending.json")
            try Data([0]).write(to: journal)
            XCTAssertThrowsError(try ssd.transfer(a, ["onMount"], folder: a.repo))
            XCTAssertTrue(try journal.exists())
        }
    }
}

extension SyncTests {
    func testDirectSSDDetectsSourceChangeBeforePublication() throws {
        try fixture { gig, _ in
            let folder = gig.repo.deletingLastPathComponent().child("SSD")
            try folder.make()
            let id = UUID()
            try Sync.initializeRepository(folder, identifier: id)
            let ssd = ExternalSSD(volume: UUID(), path: ["SSD"], repository: id)
            var source = Sync(repo: folder, local: gig.local, state: gig.state.child(ssd.directory),
                              media: gig.media, report: { _ in }, check: {})
            source.checkpoint = { step in
                if step == "uploaded" { try Data([8]).write(to: gig.media[0].child("song.wav")) }
            }
            XCTAssertThrowsError(try ssd.transfer(source, ["push"], folder: folder))
            let head: UUID? = try folder.child("HEAD.json").read()
            XCTAssertNil(head)
            XCTAssertTrue(try fm.contentsOfDirectory(atPath: folder.child("snapshots").path).isEmpty)
        }
    }
}

extension SyncTests {
    func testProgressThroughSSDCopyAndPull() throws {
        let temp = fm.temporaryDirectory.child(UUID().uuidString)
        try temp.make()
        defer { try? fm.removeItem(at: temp) }
        let folder = temp.child("Repository")
        try folder.make()
        var a = Sync(repo: folder, local: temp.child("A"), state: temp.child("sa"), check: {})
        try a.execute(["init"])
        try a.local.make()
        try a.local.child("Subfolder").make()
        let bytes = Data(repeating: 3, count: 3500000)
        try bytes.write(to: a.local.child("Subfolder/song"))
        try Data([1]).write(to: a.local.child("master.db"))
        var events = [TransferProgress]()
        a.progress = { events.append($0) }
        a.directSSD = true
        try a.execute(["push"])
        for phase in ["Calculating local SHA-256 checksums", "Copying to SSD", "Verifying SSD checksums", "Rechecking source checksums"] {
            let item = try XCTUnwrap(events.last(where: { $0.phase == phase }), phase)
            XCTAssertEqual(item.files, 2, phase)
            XCTAssertEqual(item.bytes, 3500001, phase)
            XCTAssertEqual(item.fraction, 1, phase)
        }
        var b = Sync(repo: folder, local: temp.child("B"), state: temp.child("sb"), check: {})
        b.progress = a.progress
        try b.execute(["pull"])
        XCTAssertEqual(try Data(contentsOf: b.local.child("Subfolder/song")), bytes)
        try b.execute(["verify"])
        try Data([9]).write(to: a.local.child("master.db"))
        try a.execute(["push"])
        try b.execute(["pull"])
        XCTAssertEqual(try Data(contentsOf: b.local.child("master.db")), Data([9]))
    }
}

extension SyncTests {
    func testMeterTimeAndCache() throws {
        var clock = 0.0
        var output = [TransferProgress]()
        let meter = TransferMeter(sink: { output.append($0) }, now: { clock })
        let entry = Entry(mode: 0o600, size: 400, hash: "test")
        meter.begin("Check", tree: ["a": entry, "b": entry])
        XCTAssertNil(output.last?.remaining)
        meter.file(cachedSize: 400)
        clock = 2
        meter.add(100)
        let partial = try XCTUnwrap(output.last)
        XCTAssertEqual(partial.fraction, 0.625)
        XCTAssertEqual(partial.remaining, 6)
        XCTAssertEqual(partial.bytesPerSecond, 50)
        XCTAssertEqual(partial.cached, 1)
        meter.add(300)
        meter.file()
        XCTAssertEqual(output.last?.fraction, 1)
        XCTAssertNil(output.last?.remaining)
        meter.begin("Empty", tree: ["empty": Entry(mode: 0o600, size: 0, hash: "test")])
        XCTAssertEqual(output.last?.fraction, 0)
        meter.file()
        XCTAssertEqual(output.last?.fraction, 1)
    }
}

extension SyncTests {
    func memoryBytes() throws -> UInt64 {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout.size(ofValue: info) / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to: &info) { ptr in
            ptr.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        guard result == KERN_SUCCESS else { throw Failure("Cannot read test memory usage") }
        return info.phys_footprint
    }

    func testBoundedHashMemory() throws {
        let root = fm.temporaryDirectory.child(UUID().uuidString)
        try root.make()
        defer { try? fm.removeItem(at: root) }
        let engine = Sync(repo: root, local: root, state: root, check: {})
        for i in 0..<16 {
            let path = root.child("Synthetic-\(i)")
            try Data([UInt8(i)]).write(to: path)
            let file = try FileHandle(forWritingTo: path)
            try file.truncate(atOffset: 8 * 1024 * 1024)
            try file.close()
        }
        let start = try memoryBytes()
        let tree = try engine.scan(root)
        let end = try memoryBytes()
        print("HASH_FOOTPRINT", start, end)
        XCTAssertEqual(tree.count, 17)
        XCTAssertLessThan(end, start + 64 * 1024 * 1024)
    }
}

extension SyncTests {
    func testLargeHashAndCopyFootprint() throws {
        let temp = fm.temporaryDirectory.child(UUID().uuidString)
        try temp.make()
        defer { try? fm.removeItem(at: temp) }
        let source = temp.child("source"), repository = temp.child("disk")
        try source.make()
        try repository.make()
        var a = Sync(repo: repository, local: source, state: temp.child("A"), report: { _ in }, check: {})
        try a.execute(["init"])
        a.directSSD = true
        var peak: UInt64 = 0
        let sample: (TransferProgress) -> Void = { _ in peak = max(peak, (try? self.memoryBytes()) ?? 0) }
        a.progress = sample
        func synthetic(_ target: URL, _ length: UInt64) throws {
            try Data([1]).write(to: target)
            let file = try FileHandle(forWritingTo: target)
            try file.truncate(atOffset: length)
            try file.close()
        }
        for i in 0..<32 { try synthetic(source.child("item-\(i)"), 16 * 1024 * 1024) }
        let start = try memoryBytes()
        try a.execute(["push"])
        var b = Sync(repo: repository, local: temp.child("target"), state: temp.child("B"), report: { _ in }, check: {})
        b.directSSD = true
        b.progress = sample
        try b.execute(["pull"])
        try b.execute(["verify"])
        print("COPY_MEMORY", start, peak, try memoryBytes())
        XCTAssertLessThan(peak, start + 128 * 1024 * 1024)
        let large = temp.child("large")
        try large.make()
        for i in 0..<352 { try synthetic(large.child("track-\(i)"), 128 * 1024 * 1024) }
        let meter = TransferMeter(sink: sample)
        peak = 0
        let before = try memoryBytes()
        try meter.inventory([large])
        let files = try a.scan(large, pass: QuickScan(), meter: meter)
        print("LARGE_MEMORY", before, peak, try memoryBytes(), files.count)
        XCTAssertLessThan(peak, before + 64 * 1024 * 1024)
        XCTAssertEqual(files.count, 353)
    }
}

extension SyncTests {
    func testInstallerDockSelection() throws {
        let folder = fm.temporaryDirectory.child("Applications/RB Sync")
        let current: [Installation.Tile] = [["tile-type": "spacer-tile"]]
        let wanted = Set(Installation.products.prefix(2).map { $0.identifier })
        let first = Installation.dockItems(current, selected: wanted, folder: folder)
        XCTAssertEqual(first.count, 3)
        let second = Installation.dockItems(first + [first[1]], selected: wanted, folder: folder)
        XCTAssertTrue((first as NSArray).isEqual(to: second))
        let moved = Installation.dockItems(second, selected: wanted, folder: folder.child("new"))
        let data = try XCTUnwrap(moved[2]["tile-data"] as? Installation.Tile)
        let url = try XCTUnwrap(data["file-data"] as? Installation.Tile)
        let text = try XCTUnwrap(url["_CFURLString"] as? String)
        XCTAssertEqual(URL(string: text)?.path, folder.child("new").child("RB Sync – RB.app").path)
        XCTAssertEqual(moved.first?["tile-type"] as? String, "spacer-tile")
        XCTAssertTrue((first as NSArray).isEqual(to: Installation.dockItems(first, selected: [], folder: folder)))
    }

    func testInstallSignedPayloadInTemporaryDirectory() throws {
        let products = Bundle(for: SyncTests.self).bundleURL.deletingLastPathComponent()
        let installer = products.child("RB Sync Installer.app")
        guard let bundle = Bundle(url: installer) else { throw XCTSkip("Build the Installer target first.") }
        let version = try XCTUnwrap(bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String)
        let source = installer.child("Contents/Helpers")
        let temp = fm.temporaryDirectory.child(UUID().uuidString)
        try temp.make()
        defer { try? fm.removeItem(at: temp) }
        let apps = temp.child("Applications")
        let installed = apps.child("RB Sync")
        let retired = temp.child("old")
        func install() throws {
            try Installation.install(payload: source, at: apps, version: version) { old in
                try fm.moveItem(at: old, to: retired)
            }
        }
        try install()
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: installed.path).count, 4)
        XCTAssertThrowsError(try Installation.install(payload: source, at: apps, version: "wrong"))
        try install()
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: retired.path).count, 4)
        for target in DockTarget.allCases {
            let item = installed.child(target.launcher).child("Contents/Resources/Launch.rbsync")
            XCTAssertEqual(DockTarget.request(item, beside: installed.child("RB Sync.app")), target)
        }
        let extra = installed.child("preserve")
        try Data([42]).write(to: extra)
        XCTAssertThrowsError(try install())
        XCTAssertEqual(try Data(contentsOf: extra), Data([42]))
    }
}

extension SyncTests {
    func testDisk(_ device: Sync) throws -> ExternalSSD {
        ExternalSSD(volume: UUID(), path: [], repository: try device.repo.child("repository.json").read())
    }

    func testSSDRecoveryAtPublicationBoundaries() throws {
        for point in ["beforeComplete", "beforeHead", "afterHead"] {
            try fixture { gig, _ in
                let ssd = try testDisk(gig)
                let head = gig.repo.child("HEAD.json")
                let old: UUID = try head.read()
                var fault = gig
                fault.checkpoint = { if $0 == point { throw Failure("Simulated interruption") } }
                XCTAssertThrowsError(try ssd.transfer(fault, ["push"], folder: gig.repo))
                XCTAssertTrue(ExternalSSD.interrupted(gig.state))
                XCTAssertThrowsError(try ssd.transfer(gig, ["status"], folder: gig.repo)) {
                    XCTAssertEqual(($0 as? Failure)?.code, 6)
                }
                if point == "afterHead" {
                    XCTAssertNotEqual(try head.read() as UUID, old)
                    XCTAssertFalse(ExternalSSD.interrupted(gig.state))
                } else {
                    XCTAssertEqual(try head.read() as UUID, old)
                    XCTAssertTrue(ExternalSSD.interrupted(gig.state))
                    var resumed = gig, reused = 0
                    resumed.checkpoint = { if $0 == "ssdBlockReused" { reused += 1 } }
                    try ssd.transfer(resumed, ["resumeSSD"], folder: gig.repo)
                    XCTAssertGreaterThan(reused, 0)
                }
                try ssd.transfer(gig, ["verify"], folder: gig.repo)
            }
        }
    }

    func testLockedPublishRetainsCopyAndDoesNotBreakOtherLock() throws {
        try fixture { gig, _ in
            let ssd = try testDisk(gig)
            let lock = gig.repo.child("publish.lock")
            try lock.make()
            XCTAssertThrowsError(try ssd.transfer(gig, ["push"], folder: gig.repo))
            XCTAssertTrue(try lock.exists())
            XCTAssertTrue(ExternalSSD.interrupted(gig.state))
            XCTAssertFalse(try gig.state.child("pending.json").exists())
            try fm.removeItem(at: lock)
            try ssd.transfer(gig, ["resumeSSD"], folder: gig.repo)
            try ssd.transfer(gig, ["verify"], folder: gig.repo)
        }
    }

    func testManualStopRequiresExplicitResume() throws {
        try fixture { gig, _ in
            let ssd = try testDisk(gig)
            let gate = TransferControl()
            var a = gig
            a.control = gate
            a.checkpoint = { if $0 == "ssdBlockWritten" { gate.request(pause: false, stop: true) } }
            XCTAssertThrowsError(try ssd.transfer(a, ["push"], folder: a.repo)) {
                XCTAssertEqual(($0 as? Failure)?.code, 9)
            }
            XCTAssertTrue(ExternalSSD.manuallyStopped(gig.state))
            XCTAssertThrowsError(try ssd.transfer(gig, ["onMount"], folder: gig.repo))
            try ssd.transfer(gig, ["resumeSSD"], folder: gig.repo)
            XCTAssertFalse(ExternalSSD.manuallyStopped(gig.state))
            try ssd.transfer(gig, ["verify"], folder: gig.repo)
        }
    }

    func testPauseContinueAndFinalBoundary() throws {
        let control = TransferControl()
        XCTAssertTrue(control.request(pause: true))
        let entered = DispatchSemaphore(value: 0), done = DispatchSemaphore(value: 0)
        DispatchQueue.global().async {
            entered.signal()
            do { try control.poll() } catch { XCTFail("Unexpected stop") }
            done.signal()
        }
        XCTAssertEqual(entered.wait(timeout: .now() + 2), .success)
        XCTAssertEqual(done.wait(timeout: .now() + 0.05), .timedOut)
        XCTAssertTrue(control.request(pause: false))
        XCTAssertEqual(done.wait(timeout: .now() + 2), .success)
        try control.poll(final: true)
        XCTAssertFalse(control.request(pause: false, stop: true))
    }

    func testSSDSpaceDropsOrIdentityChangesMidCopy() throws {
        for replace in [false, true] {
            try fixture { gig, _ in
                let disk = try testDisk(gig)
                let head = gig.repo.child("HEAD.json")
                let original: UUID = try head.read()
                var a = gig, writing = false
                try Data(repeating: 7, count: 35 * 1024 * 1024).write(to: a.media[0].child("song.wav"))
                a.checkpoint = { if $0 == "ssdBlockWritten" { writing = true } }
                a.capacity = { _ in !replace && writing ? 1024 : UInt64.max }
                a.volumeCheck = { if replace && writing { throw Failure("Wrong SSD", 8) } }
                XCTAssertThrowsError(try disk.transfer(a, ["push"], folder: a.repo)) {
                    XCTAssertEqual(($0 as? Failure)?.code, replace ? 8 : 5)
                }
                XCTAssertTrue(ExternalSSD.interrupted(a.state))
                XCTAssertEqual(try head.read() as UUID, original)
                try disk.transfer(gig, ["resumeSSD"], folder: gig.repo)
                try disk.transfer(gig, ["verify"], folder: gig.repo)
            }
        }
    }

    // Up to 1.0.0 (7) a list of characters rejected names that macOS stores on
    // exFAT without trouble, for example a track with an invisible character.
    func testUnusualNamesArePublishedUnchanged() throws {
        try fixture { gig, studio in
            var a = gig, b = studio
            a.layout = { _ in VolumeLayout(unit: 131072, exFAT: true) }
            b.layout = a.layout
            let names = ["a\u{200B}b.mp3", "what?.mp3", "a: b.mp3", "end.", "space ", "Straße.mp3", "STRASSE2.mp3"]
            for name in names { try Data(name.utf8).write(to: a.media[0].child(name)) }
            let ssd = try testDisk(gig)
            try ssd.transfer(a, ["push"], folder: gig.repo)
            try ssd.transfer(b, ["pull"], folder: gig.repo)
            for name in names { XCTAssertEqual(try Data(contentsOf: studio.media[0].child(name)), Data(name.utf8)) }
            XCTAssertFalse(try fm.contentsOfDirectory(atPath: gig.repo.path).contains { $0.hasPrefix(".RB-Probe-") })
        }
    }

    func testNamePreselection() {
        XCTAssertEqual(Preflight.unusual(["Música 音楽.wav", "Song.mp3", "Other.mp3"]), [])
        for name in ["a?", "a.", "a ", "a\u{200B}", "a\u{F025}", String(repeating: "a", count: 230)] {
            XCTAssertEqual(Preflight.unusual([name, "b"]), [name])
        }
        XCTAssertEqual(Preflight.unusual(["Straße", "STRASSE", "b"]).count, 2)
        XCTAssertEqual(visibleName("a\u{200B}b.mp3"), "a⟨U+200B⟩b.mp3")
        XCTAssertEqual(visibleName("a "), "a⟨space⟩")
    }

    // The test volume is case-insensitive and limits names to 255 characters.
    func testProbeReportsWhatTheVolumeCannotStore() throws {
        try fixture { gig, _ in
            let long = String(repeating: "a", count: 256)
            let found = try Preflight.unstorable(["Song", "good?", "song", long], at: gig.repo)
            XCTAssertEqual(found.map { $0.0 }, ["song", long])
            XCTAssertThrowsError(try Preflight.unstorable(["x?"], at: gig.repo.child("missing")))
        }
    }

    func testAllProblemsAreReportedBeforeAnythingIsCopied() throws {
        try fixture { gig, _ in
            let music = gig.media[0], old: UUID = try gig.repo.child("HEAD.json").read()
            let locked = music.child("locked.wav"), closed = music.child("Closed")
            try Data([1]).write(to: locked)
            try closed.make()
            try fm.createSymbolicLink(at: music.child("link.wav"), withDestinationURL: locked)
            try fm.createSymbolicLink(at: gig.local.child("link.db"), withDestinationURL: locked)
            try fm.setAttributes([.posixPermissions: 0], ofItemAtPath: locked.path)
            try fm.setAttributes([.posixPermissions: 0], ofItemAtPath: closed.path)
            defer { try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: closed.path) }
            for command in ["push", "sync", "pull", "verify", "launch"] {
                XCTAssertThrowsError(try gig.execute([command]), command) { error in
                    let failure = error as? Failure
                    XCTAssertEqual(Set(failure?.problems.map(\.name) ?? []), ["locked.wav", "Closed", "link.wav", "link.db"], command)
                    XCTAssertTrue(failure?.message.contains("4 items") == true, failure?.message ?? "")
                    XCTAssertFalse(TransferDiagnostics.event(command: command, phase: nil, error: error).contains("locked"))
                }
            }
            XCTAssertEqual(try gig.repo.child("HEAD.json").read() as UUID, old)
        }
    }

    func testPartialDetectionIsReadOnlyAndExcludesCurrentJob() throws {
        try fixture { gig, _ in
            let active = UUID()
            let other = gig.repo.child(".RB-Partial-" + UUID().uuidString)
            try other.make()
            try gig.repo.child(".RB-Partial-" + active.uuidString).make()
            try gig.repo.child(".RB-Partial-invalid").make()
            XCTAssertEqual(try ExternalSSD.otherPartials(gig.repo, excluding: active), 1)
            XCTAssertTrue(try other.exists())
        }
    }

    func testLogUsesOnlySafeCategories() {
        let line = TransferDiagnostics.event(command: "private-name", phase: "Copying secret-track",
            error: Failure("External SSD · EDQUOT /private/secret-file", 5))
        XCTAssertTrue(line.contains("EDQUOT"))
        XCTAssertFalse(line.contains("private"))
        XCTAssertFalse(line.contains("secret"))
    }
}

extension SyncTests {
    func testExFATSidecarsDoNotReplaceUserFiles() throws {
        try fixture { gig, studio in
            var a = gig, b = studio
            a.layout = { _ in VolumeLayout(unit: 131072, exFAT: true) }
            b.layout = a.layout
            try a.execute(["push"])
            let id: UUID = try gig.repo.child("HEAD.json").read()
            let folder = gig.repo.child("snapshots").child(id.uuidString).child("library")
            let extra = folder.child("._master.db")
            try Data([0,5,22,7,0,2,0,0]).write(to: extra)
            try a.execute(["verify"])
            try b.execute(["restore", id.uuidString])
            XCTAssertFalse(try studio.local.child("._master.db").exists())
            try assertVersion(studio, 2)
            try Data([99]).write(to: extra)
            XCTAssertThrowsError(try a.execute(["verify"]))
            XCTAssertEqual(try Data(contentsOf: extra), Data([99]))
        }
    }

    func testForgottenDownloadStatusExcludesOrdinaryBackups() throws {
        try fixture { gig, studio in
            try gig.execute(["push"])
            let ssd = try testDisk(gig)
            var b = studio
            b.checkpoint = { if $0 == "ssdBlockWritten" { throw Failure("Stop") } }
            XCTAssertThrowsError(try ssd.transfer(b, ["pull"], folder: b.repo))
            try ssd.transfer(studio, ["forgetSSD"], folder: studio.repo)
            let backup = studio.local.deletingLastPathComponent().child("RB-Backup-" + UUID().uuidString + "-0")
            try backup.make()
            var status = ""
            b.report = { status = $0 }
            try ssd.transfer(b, ["status"], folder: b.repo)
            XCTAssertTrue(status.contains("Forgotten local staging folders: 1"), status)
            XCTAssertTrue(try backup.exists())
            try assertVersion(studio, 1)
        }
    }
}
