import Foundation

if Bundle.main.bundleURL.pathExtension == "app" { Desktop.start() }

let args = Array(CommandLine.arguments.dropFirst())
let env = ProcessInfo.processInfo.environment
let home = fm.homeDirectoryForCurrentUser
func location(_ key: String, _ path: String) -> URL {
    env[key].map { URL(fileURLWithPath: $0) } ?? home.child(path)
}
guard let path = env["RB_REPO"], path.hasPrefix("/"),
      (args.count == 1 && ["init","status","push","pull","sync","history"].contains(args[0]))
      || (args.count == 2 && args.first == "restore") else {
    print("RB_REPO=/absolute/path rb-sync init|status|push|pull|sync|history|restore <id>")
    exit(2)
}
do {
    try Sync(repo: URL(fileURLWithPath: path),
             local: location("RB_LIBRARY", "Library/Pioneer/rekordbox"),
             state: location("RB_STATE", "Library/Application Support/RBSync"),
             media: (env["RB_MEDIA"] ?? "").split(separator: ":").map { URL(fileURLWithPath: String($0)) },
             traktor3: env["RB_TRAKTOR3"].map { URL(fileURLWithPath: $0) },
             traktor4: env["RB_TRAKTOR4"].map { URL(fileURLWithPath: $0) }).execute(args)
} catch let error as Failure {
    print(error.message)
    exit(error.code)
} catch {
    print(error.localizedDescription, "Sync incomplete. Check the mount and library before opening rekordbox.")
    exit(1)
}
