import AppKit
import RBSyncCore

final class Launcher: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        guard let deck = DockTarget.allCases.first(where: { $0.identifier == Bundle.main.bundleIdentifier }) else {
            NSApp.terminate(nil)
            return
        }
        deck.forward()
    }
}

let launcher = Launcher()
let app = NSApplication.shared
app.setActivationPolicy(.accessory)
app.delegate = launcher
app.run()
