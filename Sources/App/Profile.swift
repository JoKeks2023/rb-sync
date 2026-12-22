import Foundation
import RBSyncCore

// Development runs and previews never read the installed setup. The shared
// Xcode scheme sets RB_SYNC_PROFILE. Installed apps start without it.
enum Profile {
    static let name: String? = {
        let env = ProcessInfo.processInfo.environment
        if env["XCODE_RUNNING_FOR_PREVIEWS"] == "1" { return "Preview" }
        guard let name = env["RB_SYNC_PROFILE"], !name.isEmpty,
              name.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber) }) else { return nil }
        return name
    }()

    static let defaults: UserDefaults = name.flatMap { UserDefaults(suiteName: "com.jokeks2023.rbsync.profile." + $0) } ?? .standard
    static var state: URL {
        fm.homeDirectoryForCurrentUser.child("Library/Application Support/" + (name.map { "RBSync-" + $0 } ?? "RBSync"))
    }
    // Isolated profiles start without a library instead of the real one.
    static var library: String {
        name == nil ? fm.homeDirectoryForCurrentUser.child("Library/Pioneer/rekordbox").path : ""
    }
}
