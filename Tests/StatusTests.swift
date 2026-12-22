import XCTest
@testable import RBSyncCore

extension SyncTests {
    func testStatusReportsDifferentPathsWithoutRevealingThem() throws {
        try fixture { first, b in
            var a = first, output = ""
            a.report = { output = $0 }
            try a.execute(["push"])
            try b.execute(["pull"])
            try a.execute(["status"])
            // Both synthetic devices live in different folders.
            XCTAssertTrue(output.contains("different absolute path: Tracks"), output)
            XCTAssertFalse(output.contains(b.media[0].path), output)
            let receipts = try fm.contentsOfDirectory(atPath: a.repo.child("devices").path)
            XCTAssertEqual(receipts.count, 2)
            for name in receipts {
                let url = a.repo.child("devices").child(name)
                XCTAssertFalse(try String(contentsOf: url).replacingOccurrences(of: "\\/", with: "/").contains(a.repo.deletingLastPathComponent().path))
                // Receipts written by 0.2.4 have no folder digests.
                var json = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as! [String: Any]
                XCTAssertNotNil(json.removeValue(forKey: "folders"))
                try JSONSerialization.data(withJSONObject: json).write(to: url)
            }
            try a.execute(["status"])
            XCTAssertFalse(output.contains("different absolute path"), output)
        }
    }

    func testStatusReportsLockAndBackups() throws {
        try fixture { first, second in
            var b = second, output = ""
            b.report = { output = $0 }
            try first.execute(["push"])
            try b.execute(["pull"])
            try b.execute(["status"])
            XCTAssertTrue(output.contains("Retained local backup folders: "), output)
            XCTAssertFalse(output.contains("Publication lock"), output)
            let lock = b.repo.child("publish.lock")
            try Data("{}".utf8).write(to: lock)
            try b.execute(["status"])
            XCTAssertTrue(output.contains("Publication lock present"), output)
            XCTAssertTrue(try lock.exists())
        }
    }

    func testDamagedIndexAndStateStopEveryCommand() throws {
        try fixture { a, b in
            try a.execute(["push"])
            for file in [a.repo.child("HEAD.json"), b.state.child("state.json")] {
                let good = try Data(contentsOf: file)
                for bad in [Data(), good.prefix(good.count / 2), Data("garbage".utf8)] {
                    try bad.write(to: file)
                    for command in ["status", "pull", "push", "sync", "launch"] { expectRecovery(b, command: command) }
                    XCTAssertEqual(try Data(contentsOf: file), Data(bad))
                }
                try good.write(to: file)
                try assertVersion(b, 1)
            }
            try b.execute(["pull"])
            try assertVersion(b, 2)
        }
    }

    func testPathDiagnosticsContainOnlyCounts() {
        var report = TrackReport(app: "rekordbox")
        report.counts = [.found: 3, .missing: 2]
        report.examples = [.missing: [TrackExample(path: "/secret/private.wav", candidate: nil)]]
        report.sources = ["secret.xml"]
        let line = TransferDiagnostics.paths(report)
        XCTAssertTrue(line.contains("missing=2"), line)
        XCTAssertFalse(line.contains("secret") || line.contains("private"), line)
        XCTAssertFalse(TransferDiagnostics.paths(TrackReport(app: "secret")).contains("secret"))
    }

    func testManyFilesStaySmallInMemory() throws {
        try fixture { a, b in
            for folder in 0..<40 {
                let dir = a.media[0].child("Set \(folder)")
                try dir.make()
                for file in 0..<250 { try Data("\(folder)-\(file)".utf8).write(to: dir.child("track \(file).wav")) }
            }
            let before = try memoryBytes(), start = Date()
            try a.execute(["push"])
            try b.execute(["pull"])
            try a.execute(["sync"])
            let used = Int64(try memoryBytes()) - Int64(before)
            print("10,000 files · \(Date().timeIntervalSince(start)) s · \(used / 1_048_576) MB")
            XCTAssertEqual(try a.scan(a.media[0]), try b.scan(b.media[0]))
            XCTAssertLessThan(used, 150 * 1_048_576)
        }
    }
}
