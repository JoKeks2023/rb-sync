import XCTest
@testable import RBSync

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
