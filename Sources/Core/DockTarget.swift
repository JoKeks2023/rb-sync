import AppKit

public enum DockTarget: String, CaseIterable {
    case rb, t3, t4
    public var title: String {
        switch self {
        case .rb: return "rekordbox"
        case .t3: return "Traktor Pro 3"
        case .t4: return "Traktor Pro 4"
        }
    }
    public var launcher: String { "RB Sync – " + rawValue.uppercased() + ".app" }
    public var identifier: String { "com.jokeks2023.rbsync.launcher." + rawValue }

    public static func request(_ file: URL, beside desktop: URL) -> DockTarget? {
        allCases.first { target in
            let expected = desktop.deletingLastPathComponent().child(target.launcher)
                .child("Contents/Resources/Launch.rbsync")
            return file.isFileURL && file.standardizedFileURL.path == expected.standardizedFileURL.path
        }
    }

    public func forward() {
        let bundle = Bundle.main.bundleURL
        let desktop = bundle.deletingLastPathComponent().child("RB Sync.app")
        let file = bundle.child("Contents/Resources/Launch.rbsync")
        guard Bundle(url: desktop)?.bundleIdentifier == "com.jokeks2023.rbsync",
              Self.request(file, beside: desktop) == self else {
            showError("Keep the launcher beside RB Sync.app and retain both original names.")
            return
        }
        NSWorkspace.shared.open([file], withApplicationAt: desktop, configuration: .init()) { _, error in
            DispatchQueue.main.async {
                if let error = error { showError(error.localizedDescription) }
                else { NSApp.terminate(nil) }
            }
        }
    }

    private func showError(_ reason: String) {
        let alert = NSAlert()
        alert.messageText = "Could not open RB Sync"
        alert.informativeText = reason
        alert.runModal()
        NSApp.terminate(nil)
    }
}
