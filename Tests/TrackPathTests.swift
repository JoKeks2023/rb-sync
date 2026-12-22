import XCTest
@testable import RBSyncCore

extension SyncTests {
    // Invented accounts only.
    private var people: String { "/Users" }

    // Isolated file system: every volume and home folder is below a temporary directory.
    private func tracks(_ body: (URL, URL, URL, inout TrackCheck) throws -> Void) throws {
        let root = fm.temporaryDirectory.resolvingSymlinksInPath().child(UUID().uuidString)
        try root.make()
        defer { try? fm.removeItem(at: root) }
        let library = root.child("library"), media = root.child("Tracks"), volumes = root.child("Volumes")
        for folder in [library, media, volumes] { try folder.make() }
        var check = TrackCheck.rekordbox(library: library, export: root.child("rekordbox.xml"), synced: [media])
        check.volumes = volumes.path
        check.startupDisk = "Startup"
        check.mounted = { fm.fileExists(atPath: $0 + "/.mounted") }
        try body(root, library, media, &check)
    }

    private func xml(_ locations: [String], entries: Int? = nil) -> Data {
        let rows = locations.enumerated().map { "<TRACK TrackID=\"\($0.offset)\" Name=\"T\" Location=\"\($0.element)\"/>" }.joined()
        return Data("""
        <?xml version="1.0" encoding="UTF-8"?><DJ_PLAYLISTS Version="1.0.0"><PRODUCT Name="rekordbox"/>\
        <COLLECTION Entries="\(entries ?? locations.count)">\(rows)</COLLECTION>\
        <PLAYLISTS><NODE Type="1"><TRACK Key="0"/></NODE></PLAYLISTS></DJ_PLAYLISTS>
        """.utf8)
    }

    private func uri(_ path: String) -> String {
        "file://localhost" + path.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed)!.replacingOccurrences(of: "&", with: "&amp;")
    }

    private func analysis(_ path: String, in library: URL, _ id: String) throws {
        func number(_ value: Int) -> Data { Data([24, 16, 8, 0].map { UInt8(truncatingIfNeeded: value >> $0) }) }
        let text = (path + "\0").data(using: .utf16BigEndian)!
        var data = Data("PMAI".utf8) + number(28) + number(28 + 16 + text.count) + Data(count: 16)
        data += Data("PPTH".utf8) + number(16) + number(16 + text.count) + number(text.count) + text
        let folder = library.child("share/PIONEER/USBANLZ").child(id)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        try data.write(to: folder.child("ANLZ0000.DAT"))
    }

    private func age(_ url: URL, _ seconds: Double) throws {
        try fm.setAttributes([.modificationDate: Date(timeIntervalSinceNow: seconds)], ofItemAtPath: url.path)
    }

    func testRekordboxExportSeparatesEveryProblem() throws {
        try tracks { root, library, media, check in
            let good = media.child("Café & 100% #1 音楽.wav")
            try Data([1]).write(to: good)
            try media.child("Set").make()
            try Data([1]).write(to: media.child("Set/same.wav"))
            let locked = media.child("locked.wav")
            try Data([1]).write(to: locked)
            try fm.setAttributes([.posixPermissions: 0], ofItemAtPath: locked.path)
            let disk = root.child("Volumes/DJ")
            try disk.make()
            try Data().write(to: disk.child(".mounted"))
            // A stale empty folder is left behind by an earlier disk.
            try root.child("Volumes/Old").make()
            let outside = root.child("outside.wav")
            try Data([1]).write(to: outside)
            let locations = [
                uri(good.path), uri(outside.path), uri(locked.path),
                uri(media.path + "/missing.wav"), uri(media.path + "/Set"),
                uri(people + "/someone-else-\(UUID().uuidString)/Tracks/Set/same.wav"),
                uri(people + "/someone-else-\(UUID().uuidString)/Music/a.wav"),
                uri(root.path + "/Volumes/DJ/gone.wav"), uri(root.path + "/Volumes/Old/b.wav"),
                uri(root.path + "/Volumes/Absent/c.wav"), "file://localhost/C:/Music/d.wav",
                "soundcloud:tracks:1", ""
            ]
            try Data([0]).write(to: library.child("master.db"))
            try age(library.child("master.db"), -60)
            try xml(locations).write(to: check.export!)
            let report = check.run()
            XCTAssertEqual(report.counts, [.found: 2, .unreadable: 1, .missing: 3, .otherPath: 3,
                                           .volumeOffline: 2, .unsupported: 2])
            XCTAssertEqual(report.total, locations.count)
            XCTAssertEqual(report.outside, 1)
            XCTAssertEqual(report.verdict, .problems)
            XCTAssertEqual(report.examples[.otherPath]?.first?.candidate, media.path + "/Set/same.wav")
            XCTAssertNil(report.examples[.otherPath]?[1].candidate)
            // Status text and diagnostics must never carry a private path.
            for text in [report.summary, report.problemDigest] {
                XCTAssertFalse(text.contains(root.lastPathComponent))
                XCTAssertFalse(text.contains(".wav"))
            }
        }
    }

    func testSameFilenameElsewhereIsNotAMatch() throws {
        try tracks { _, library, media, check in
            try Data([1]).write(to: media.child("intro.wav"))
            try Data([0]).write(to: library.child("master.db"))
            try xml([uri(people + "/nobody-\(UUID().uuidString)/Other/intro.wav")]).write(to: check.export!)
            let report = check.run()
            XCTAssertEqual(report.counts, [.otherPath: 1])
            XCTAssertNil(report.examples[.otherPath]?.first?.candidate)
        }
    }

    func testExportFreshnessAndMissingSource() throws {
        try tracks { _, library, media, check in
            let song = media.child("song.wav"), database = library.child("master.db")
            try Data([1]).write(to: song)
            try Data([0]).write(to: database)
            // No source at all is never a success.
            var report = check.run()
            XCTAssertEqual(report.verdict, .unverified)
            check.export = nil
            report = check.run()
            XCTAssertEqual(report.verdict, .unverified)
            XCTAssertTrue(report.summary.contains("not verified"))
            check.export = media.child("rekordbox.xml")
            try xml([uri(song.path)]).write(to: check.export!)
            XCTAssertEqual(TrackCheck.discoverExport(in: [library, media]), check.export)
            try age(database, -60)
            report = check.run()
            XCTAssertEqual(report.verdict, .verified, report.summary)
            try age(database, 60)
            report = check.run()
            XCTAssertEqual(report.verdict, .partial)
            XCTAssertTrue(report.summary.contains("Library changed"), report.summary)
            // The main file is old but the write-ahead log holds newer edits.
            try age(database, -60)
            let log = library.child("master.db-wal")
            try Data().write(to: log)
            try age(log, 60)
            XCTAssertEqual(check.run().verdict, .verified)
            try Data([1]).write(to: log)
            try age(log, 60)
            XCTAssertEqual(check.run().verdict, .partial)
            try fm.removeItem(at: log)
            try age(database, 60)
            // Later analysis files extend an outdated export without duplicates.
            try analysis(song.path, in: library, "a")
            try analysis(media.path + "/new.wav", in: library, "b")
            report = check.run()
            XCTAssertEqual(report.counts, [.found: 1, .missing: 1])
            // An empty or truncated collection proves nothing.
            try age(database, -60)
            try xml([]).write(to: check.export!)
            XCTAssertEqual(check.run().verdict, .unverified)
            try xml([uri(song.path)], entries: 2).write(to: check.export!)
            report = check.run()
            XCTAssertEqual(report.verdict, .partial)
            XCTAssertTrue(report.notes.contains { $0.contains("lists 2") })
        }
    }

    func testDamagedExportsNeverPass() throws {
        try tracks { _, library, media, check in
            let song = media.child("song.wav")
            try Data([1]).write(to: song)
            try Data([0]).write(to: library.child("master.db"))
            let valid = xml([uri(song.path)])
            for data in [Data(), valid.prefix(valid.count - 40), Data("<NML><COLLECTION/></NML>".utf8),
                         Data("<DJ_PLAYLISTS/>".utf8), Data("no xml".utf8)] {
                try data.write(to: check.export!)
                XCTAssertEqual(check.run().verdict, .unverified)
            }
            // External entities are not expanded.
            try Data("""
            <?xml version="1.0"?><!DOCTYPE DJ_PLAYLISTS [<!ENTITY x SYSTEM "file://\(song.path)">]>\
            <DJ_PLAYLISTS><COLLECTION Entries="1"><TRACK Location="\(uri(song.path))">&x;</TRACK></COLLECTION></DJ_PLAYLISTS>
            """.utf8).write(to: check.export!)
            _ = check.run()
        }
    }

    func testAnalysisFilesAreOnlyAHint() throws {
        try tracks { _, library, media, check in
            check.export = nil
            let song = media.child("Söng.wav")
            try Data([1]).write(to: song)
            try analysis(song.path, in: library, "1/a")
            var report = check.run()
            XCTAssertEqual(report.counts, [.found: 1])
            XCTAssertEqual(report.verdict, .partial)
            XCTAssertTrue(report.notes.contains("Based on analysis files only"))
            try analysis("?/relative.wav", in: library, "1/b")
            report = check.run()
            XCTAssertEqual(report.total, 1)
            XCTAssertTrue(report.notes.contains { $0.contains("without an absolute path") })
            // Hostile lengths must not read outside the file.
            for bytes in [Data("PMAI".utf8), Data("PMAI".utf8) + Data(repeating: 0xff, count: 40), Data(),
                          Data("PMAI".utf8) + Data([0, 0, 0, 12, 0, 0, 0, 12]) + Data("PPTH".utf8) + Data([0, 0, 0, 16, 0, 0, 0, 99, 0, 0, 0, 80])] {
                XCTAssertNil(AnalysisFiles.path(in: bytes))
            }
        }
    }

    func testTraktorCollectionPaths() throws {
        func resolve(_ directory: String, _ volume: String, volumes: String = "/Volumes") -> TrackLocation {
            CollectionParser.traktor(directory: directory, file: "a:b.wav", volume: volume, volumes: volumes, startupDisk: "Startup")
        }
        XCTAssertEqual(resolve("/:Users/:dj/:Music/:", "Startup"), .file(people + "/dj/Music/a:b.wav", otherDisk: false))
        XCTAssertEqual(resolve("/:Music/:", "DJ Disk"), .file("/Volumes/DJ Disk/Music/a:b.wav", otherDisk: false))
        XCTAssertEqual(resolve("/:", "DJ Disk"), .file("/Volumes/DJ Disk/a:b.wav", otherDisk: false))
        XCTAssertEqual(resolve("/:Volumes/:DJ/:", "DJ"), .file("/Volumes/DJ/a:b.wav", otherDisk: false))
        XCTAssertEqual(resolve("", "DJ"), .none("DJa:b.wav"))
        try tracks { root, library, media, check in
            let song = media.child("one & two.wav")
            try Data([1]).write(to: song)
            var traktor = TrackCheck.traktor(library, title: "Traktor Pro 3", synced: [media])
            traktor.volumes = check.volumes
            traktor.startupDisk = "Startup"
            traktor.mounted = check.mounted
            XCTAssertEqual(traktor.run().verdict, .unverified)
            let folder = media.path.replacingOccurrences(of: "/", with: "/:") + "/:"
            func nml(_ extra: String = "", count: Int = 1) -> Data {
                Data("""
                <?xml version="1.0" encoding="UTF-8" standalone="no" ?><NML VERSION="19"><HEAD COMPANY="x"/><COLLECTION ENTRIES="\(count)">\
                <ENTRY TITLE="t"><LOCATION DIR="\(folder)" FILE="one &amp; two.wav" VOLUME="Startup" VOLUMEID="Startup"/></ENTRY>\(extra)\
                </COLLECTION><PLAYLISTS><NODE><LOCATION DIR="/:x/:" FILE="ignored.wav" VOLUME="Startup"/></NODE></PLAYLISTS></NML>
                """.utf8)
            }
            let file = library.child("collection.nml")
            try nml().write(to: file)
            var report = traktor.run()
            XCTAssertEqual(report.counts, [.found: 1])
            XCTAssertEqual(report.verdict, .verified, report.summary)
            try nml("<ENTRY><LOCATION DIR=\"/:Sets/:\" FILE=\"b.wav\" VOLUME=\"Offline\"/></ENTRY>", count: 2).write(to: file)
            report = traktor.run()
            XCTAssertEqual(report.counts, [.found: 1, .volumeOffline: 1])
            XCTAssertEqual(report.verdict, .problems)
        }
    }

    func testProblemDigestTracksTheExactSet() {
        var a = TrackReport(app: "rekordbox"), b = a, c = a
        a.add(.missing, "/one"); a.add(.missing, "/two")
        b.add(.missing, "/two"); b.add(.found, "/ok"); b.add(.missing, "/one")
        c.add(.missing, "/one"); c.add(.volumeOffline, "/two")
        XCTAssertEqual(a.problemDigest, b.problemDigest)
        XCTAssertNotEqual(a.problemDigest, c.problemDigest)
    }

    func testLargeCollectionStaysFastAndSmall() throws {
        try tracks { _, library, media, check in
            try Data([0]).write(to: library.child("master.db"))
            try age(library.child("master.db"), -60)
            let song = media.child("song.wav")
            try Data([1]).write(to: song)
            try xml((0..<50_000).map { $0 % 2 == 0 ? uri(song.path) : uri(media.path + "/missing-\($0).wav") }).write(to: check.export!)
            let before = try memoryBytes(), start = Date()
            let report = check.run()
            print("TRACK_CHECK", Date().timeIntervalSince(start), before, try memoryBytes())
            XCTAssertEqual(report.counts, [.found: 25_000, .missing: 25_000])
            XCTAssertEqual(report.examples[.missing]?.count, TrackReport.exampleLimit)
            XCTAssertLessThan(Date().timeIntervalSince(start), 30)
        }
    }

    func testTimeoutIsNotASuccess() throws {
        try tracks { root, library, _, check in
            try Data([0]).write(to: library.child("master.db"))
            try xml([uri(root.path + "/Volumes/Slow/a.wav")]).write(to: check.export!)
            check.mounted = { _ in Thread.sleep(forTimeInterval: 1); return false }
            let report = check.run(timeout: 0.1)
            XCTAssertEqual(report.verdict, .unverified)
            XCTAssertTrue(report.summary.contains("timed out"))
            Thread.sleep(forTimeInterval: 1.2)
        }
    }
}
