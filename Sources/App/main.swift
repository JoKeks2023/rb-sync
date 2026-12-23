import Foundation
import RBSyncCore

// Preserve the original local setup when moving from the script-built app.
if Profile.name == nil {
    LegacySetup.migrate(UserDefaults.standard.persistentDomain(forName: "org.rbsync.desktop") ?? [:], to: .standard)
}
Desktop.start()
