import Foundation

// Preserve the original local setup when moving from the script-built app.
let preferences = UserDefaults.standard
if Profile.name == nil, !preferences.bool(forKey: "importedLegacySetup") {
    let old = preferences.persistentDomain(forName: "org.rbsync.desktop") ?? [:]
    let keys = ["repo", "library", "media", "t3", "t4", "automatic", "night",
                "app-rekordbox", "app-Traktor Pro 3", "app-Traktor Pro 4"]
    for key in keys where preferences.object(forKey: key) == nil {
        if let value = old[key] { preferences.set(value, forKey: key) }
    }
    preferences.set(true, forKey: "importedLegacySetup")
}
Desktop.start()
