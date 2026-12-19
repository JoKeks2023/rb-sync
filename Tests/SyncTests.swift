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
        XCTAssertEqual(files.keys.filter { $0.hasSuffix("track.wav") }, ["/media/Music/track.wav"])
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
