import Foundation
import RBSyncCore

let args = Array(CommandLine.arguments.dropFirst())
let env = ProcessInfo.processInfo.environment
let home = fm.homeDirectoryForCurrentUser
func location(_ key: String, _ path: String) -> URL {
    env[key].map { URL(fileURLWithPath: $0) } ?? home.child(path)
}
func folders() -> [URL] { (env["RB_MEDIA"] ?? "").split(separator: ":").map { URL(fileURLWithPath: String($0)) } }
// Local and read-only. Needs no repository.
if args == ["paths"] {
    var checks = [TrackCheck]()
    let library = location("RB_LIBRARY", "Library/Pioneer/rekordbox")
    if fm.fileExists(atPath: library.path) {
        let export = env["RB_XML"].map { URL(fileURLWithPath: $0) } ?? TrackCheck.discoverExport(in: folders())
        checks.append(.rekordbox(library: library, export: export, synced: folders()))
    }
    for (key, title) in [("RB_TRAKTOR3", "Traktor Pro 3"), ("RB_TRAKTOR4", "Traktor Pro 4")] {
        if let root = env[key] { checks.append(.traktor(URL(fileURLWithPath: root), title: title, synced: folders())) }
    }
    let reports = checks.map { $0.run() }
    for report in reports {
        print(report.app + " · " + report.summary)
        for state in TrackState.allCases where state.isProblem {
            for example in report.examples[state] ?? [] { print("  " + state.title + " · " + example.path) }
        }
        if report.outside > 0 { print("  \(report.outside) found tracks are outside the synced folders") }
    }
    if reports.contains(where: { $0.verdict == .problems }) { exit(7) }
    exit(reports.isEmpty || reports.contains { $0.verdict == .unverified } ? 10 : 0)
}
guard let path = env["RB_REPO"], path.hasPrefix("/"),
      (args.count == 1 && ["init","status","push","pull","sync","verify","history"].contains(args[0]))
      || (args.count == 2 && args.first == "restore") else {
    print("RB_REPO=/absolute/path rb-sync init|status|push|pull|sync|verify|history|restore <id>\nrb-sync paths")
    exit(2)
}
do {
    try Sync(repo: URL(fileURLWithPath: path),
             local: location("RB_LIBRARY", "Library/Pioneer/rekordbox"),
             state: location("RB_STATE", "Library/Application Support/RBSync"),
             media: folders(),
             traktor3: env["RB_TRAKTOR3"].map { URL(fileURLWithPath: $0) },
             traktor4: env["RB_TRAKTOR4"].map { URL(fileURLWithPath: $0) }).execute(args)
} catch let error as Failure {
    print(error.message)
    for problem in error.problems {
        print(problem.url.deletingLastPathComponent().path + "/" + problem.name + " · " + problem.reason)
    }
    exit(error.code)
} catch {
    print(error.localizedDescription, "Sync incomplete. Check the mount and library before opening rekordbox.")
    exit(1)
}
