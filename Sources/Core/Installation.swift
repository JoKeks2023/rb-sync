import AppKit
import Security

public enum Installation {
    public struct Product {
        public let name: String
        public let identifier: String
        public let title: String
    }

    public static let products = [
        Product(name: "RB Sync.app", identifier: "com.jokeks2023.rbsync", title: "RB Sync")
    ] + DockTarget.allCases.map { Product(name: $0.launcher, identifier: $0.identifier, title: $0.title) }

    public static var applications: URL { fm.homeDirectoryForCurrentUser.child("Applications") }
    public static var destination: URL { applications.child("RB Sync") }

    private static func check(_ root: URL, version: String?) throws {
        for app in products {
            let url = root.child(app.name)
            guard try url.exists(), let bundle = Bundle(url: url), bundle.bundleIdentifier == app.identifier,
                  let binary = bundle.executableURL, fm.isExecutableFile(atPath: binary.path) else {
                throw Failure("App fehlt oder ist unerwartet: " + app.name)
            }
            if app.identifier != products[0].identifier {
                guard try url.child("Contents/Resources/Launch.rbsync").exists() else {
                    throw Failure("Dock-Startdatei fehlt.")
                }
            }
            if let version = version {
                var code: SecStaticCode?
                guard bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String == version,
                      SecStaticCodeCreateWithPath(url as CFURL, [], &code) == errSecSuccess,
                      let code = code, SecStaticCodeCheckValidity(code, [], nil) == errSecSuccess else {
                    throw Failure("Die Signatur oder Version stimmt nicht für " + app.name)
                }
            }
        }
    }

    public static func install(payload: URL, version: String) throws {
        guard !NSWorkspace.shared.runningApplications.contains(where: { app in
            products.contains { $0.identifier == app.bundleIdentifier }
        }) else { throw Failure("Beende RB Sync über die Menüleiste und schließe die Launcher vor der Installation.") }
        try install(payload: payload, at: applications, version: version)
    }

    static func install(payload: URL, at parent: URL, version: String,
                        retire: (URL) throws -> Void = { try fm.trashItem(at: $0, resultingItemURL: nil) }) throws {
        try check(payload, version: version)
        try fm.createDirectory(at: parent, withIntermediateDirectories: true)
        let target = parent.child("RB Sync")
        let update = try target.exists()
        if update {
            let names = Set(try fm.contentsOfDirectory(atPath: target.path))
            let expected = Set(products.map { $0.name })
            guard names.subtracting([".DS_Store"]) == expected else {
                throw Failure("Der vorhandene Ordner enthält andere Dateien. Verschiebe ihn und versuche es erneut.")
            }
            try check(target, version: nil)
        }
        let stage = parent.child(".rb-install-" + UUID().uuidString)
        try stage.make()
        var swapped = false
        defer { if !swapped { try? fm.removeItem(at: stage) } }
        for item in products {
            try fm.copyItem(at: payload.child(item.name), to: stage.child(item.name))
        }
        try check(stage, version: version)
        guard renamex_np(stage.path, target.path, UInt32(update ? RENAME_SWAP : RENAME_EXCL)) == 0 else {
            throw Failure("Installation fehlgeschlagen. Schließe alle Kopien und prüfe die Schreibrechte.")
        }
        swapped = true
        if update {
            // Preserve the previous apps in Trash so the user can recover them.
            do { try retire(stage) }
            catch { throw Failure("Installiert. Die vorherigen Apps liegen noch in " + stage.lastPathComponent) }
        }
    }

    typealias Tile = [String: Any]
    static func dockItems(_ input: [Tile], selected: Set<String>, folder: URL) -> [Tile] {
        let wanted = products.filter { selected.contains($0.identifier) }
        var seen = Set<String>()
        func tile(_ app: Product) -> Tile {
            let link = folder.appendingPathComponent(app.name, isDirectory: true)
            let data: Tile = ["file-data": ["_CFURLString": link.absoluteString, "_CFURLStringType": 15] as Tile,
                              "bundle-identifier": app.identifier,
                              "file-label": String(app.name.dropLast(4)), "file-type": 41]
            return ["tile-type": "file-tile", "tile-data": data]
        }
        var output = input.compactMap { item -> Tile? in
            guard let data = item["tile-data"] as? Tile else { return item }
            let old = (data["file-data"] as? Tile)?["_CFURLString"] as? String
            let id = data["bundle-identifier"] as? String
            guard let app = wanted.first(where: { product in
                if id == product.identifier { return true }
                guard id == nil, let old = old, let url = URL(string: old), url.isFileURL else { return false }
                return url.standardizedFileURL.path == folder.child(product.name).standardizedFileURL.path
            }) else { return item }
            return seen.insert(app.identifier).inserted ? tile(app) : nil
        }
        for app in wanted where !seen.contains(app.identifier) { output.append(tile(app)) }
        return output
    }

    public static func pin(_ selected: Set<String>) throws {
        guard !selected.isEmpty else { return }
        let domain = "com.apple.dock" as CFString
        let key = "persistent-apps" as CFString
        let fallback = Failure("Das Dock konnte nicht aktualisiert werden. Ziehe die installierten Launcher aus dem Finder ins Dock.")
        guard !CFPreferencesAppValueIsForced(key, domain),
              let current = CFPreferencesCopyAppValue(key, domain) as? [Tile] else { throw fallback }
        let next = dockItems(current, selected: selected, folder: destination)
        guard !(current as NSArray).isEqual(to: next) else { return }
        CFPreferencesSetAppValue(key, next as CFArray, domain)
        guard CFPreferencesAppSynchronize(domain) else { throw fallback }
        let docks = NSRunningApplication.runningApplications(withBundleIdentifier: domain as String)
        if let dock = docks.first, !dock.terminate() { throw fallback }
    }
}
