import RBSyncCore
import SwiftUI
import AppKit
import CryptoKit
import UniformTypeIdentifiers

final class Desktop: NSObject, NSApplicationDelegate, ObservableObject {
    static let shared = Desktop()
    static func start() -> Never {
        let app = NSApplication.shared
        app.setActivationPolicy(.regular)
        app.delegate = shared
        app.run()
        exit(0)
    }
    let defaults = UserDefaults.standard
    @Published var useDJIcons = UserDefaults.standard.bool(forKey: "useDJIcons") {
        didSet {
            defaults.set(useDJIcons, forKey: "useDJIcons")
            refreshDockIcons()
        }
    }
    @Published var repo = UserDefaults.standard.string(forKey: "repo") ?? ""
    @Published var library = UserDefaults.standard.string(forKey: "library") ?? fm.homeDirectoryForCurrentUser.child("Library/Pioneer/rekordbox").path
    @Published var t3 = UserDefaults.standard.string(forKey: "t3") ?? ""
    @Published var t4 = UserDefaults.standard.string(forKey: "t4") ?? ""
    @Published var folders = UserDefaults.standard.stringArray(forKey: "media") ?? []
    @Published var busy = false { didSet { updateStatusIcon() } }
    @Published var message = "Choose a shared folder to get started." {
        didSet { item?.button?.toolTip = message }
    }
    @Published var failed = false { didSet { updateStatusIcon() } }
    @Published var history = [String]()
    @Published var automatic = UserDefaults.standard.bool(forKey: "automatic") {
        didSet {
            defaults.set(automatic, forKey: "automatic")
            if !automatic { schedule.due = nil }
        }
    }
    var schedule = AutoPublish(lastNight: UserDefaults.standard.object(forKey: "night") as? Date)
    var pending: DockTarget?
    var started = false
    var window: NSWindow!
    var item: NSStatusItem!
    var ready: Bool { !busy && !repo.isEmpty }

    private static let menuMark: NSImage = {
        let image = NSImage(size: NSSize(width: 20, height: 16), flipped: true) { _ in
            NSColor.black.setFill()
            for turn in [false, true] {
                func bar(_ x: Int, _ y: Int, _ width: Int) {
                    NSRect(x: turn ? 20 - x - width : x, y: turn ? 14 - y : y,
                           width: width, height: 2).fill()
                }
                bar(1, 4, 18)
                bar(15, 2, 2)
                bar(13, 0, 2)
                bar(15, 6, 2)
                bar(13, 8, 2)
            }
            return true
        }
        image.isTemplate = true
        return image
    }()

    private func updateStatusIcon() {
        guard let button = item?.button else { return }
        let symbol = busy ? "hourglass" : "exclamationmark.triangle.fill"
        let status = busy ? "Working" : failed ? "Needs attention" : "Idle"
        button.image = busy || failed ? NSImage(systemSymbolName: symbol, accessibilityDescription: status) : Self.menuMark
        button.setAccessibilityLabel("RB Sync, " + status)
        button.toolTip = message
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        window = NSWindow(contentViewController: NSHostingController(rootView: Dashboard(model: self)))
        window.title = "RB Sync"
        window.isReleasedWhenClosed = false
        window.center()
        item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        updateStatusIcon()
        let menu = NSMenu()
        for (title, action) in [("Open RB Sync", #selector(show)), ("Sync Now", #selector(syncNow)), ("Pull & Open rekordbox", #selector(openRB)), ("Pull & Open Traktor 3", #selector(openT3)), ("Pull & Open Traktor 4", #selector(openT4)), ("Quit RB Sync", #selector(quit))] {
            menu.addItem(withTitle: title, action: action, keyEquivalent: "").target = self
        }
        item.menu = menu
        let main = NSMenu()
        let appItem = NSMenuItem()
        main.addItem(appItem)
        appItem.submenu = menu.copy() as? NSMenu
        NSApp.mainMenu = main
        refreshDockIcons()
        show()
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(terminated(_:)),
            name: NSWorkspace.didTerminateApplicationNotification, object: nil)
        Timer.scheduledTimer(withTimeInterval: 10, repeats: true) { [weak self] _ in self?.tick() }
        started = true
        if let target = pending {
            pending = nil
            DispatchQueue.main.async { self.launch(target.title) }
        }
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        guard urls.count == 1, let file = urls.first,
              let target = DockTarget.request(file, beside: Bundle.main.bundleURL) else { return }
        if started { launch(target.title) } else { pending = target }
    }

    private func refreshDockIcons() {
        for deck in DockTarget.allCases {
            updateDockIcon(deck)
        }
    }

    private func updateDockIcon(_ deck: DockTarget) {
        let launcher = Bundle.main.bundleURL.deletingLastPathComponent().child(deck.launcher)
        guard launcher.resolvingSymlinksInPath().standardizedFileURL.path == launcher.standardizedFileURL.path,
              Bundle(url: launcher)?.bundleIdentifier == deck.identifier else { return }

        let workspace = NSWorkspace.shared
        let key = "managedIcon-" + launcher.path
        guard useDJIcons || defaults.object(forKey: key) != nil else { return }
        // Finder stores custom application icons in the resource fork of Icon<CR>.
        // Fail closed on unreadable icons and legacy ownership flags.
        let iconFile = launcher.child("Icon\r")
        func fingerprint() -> Data? {
            guard let data = try? Data(contentsOf: iconFile.child("..namedfork/rsrc")),
                  !data.isEmpty else { return nil }
            return Data(SHA256.hash(data: data))
        }
        guard let entries = try? fm.contentsOfDirectory(atPath: launcher.path) else { return }
        let hasIcon = entries.contains("Icon\r")
        if hasIcon {
            guard let owned = defaults.data(forKey: key), fingerprint() == owned else {
                message = "Preserved a custom Finder icon for " + deck.title
                return
            }
        } else {
            // An icon removed by the user must not be reinstalled on refresh.
            if defaults.object(forKey: key) != nil {
                if !useDJIcons { defaults.removeObject(forKey: key) }
                return
            }
            guard let values = try? launcher.resourceValues(forKeys: [.customIconKey]),
                  values.customIcon == nil else { return }
        }
        guard useDJIcons, let source = defaults.url(forKey: "app-" + deck.title),
              source.isFileURL, let app = Bundle(url: source),
              let executable = app.executableURL, fm.isExecutableFile(atPath: executable.path) else {
            // Only clear a custom icon previously installed by RB Sync.
            if hasIcon && !useDJIcons {
                if workspace.setIcon(nil, forFile: launcher.path, options: []) {
                    defaults.removeObject(forKey: key)
                } else {
                    message = "Could not reset the Dock icon for " + deck.title
                }
            }
            return
        }

        let original = workspace.icon(forFile: source.path)
        let icon = NSImage(size: NSSize(width: 512, height: 512), flipped: false) { rect in
            original.draw(in: rect)
            NSColor(calibratedRed: 0.45, green: 0.93, blue: 0.57, alpha: 1).setFill()
            NSBezierPath(roundedRect: NSRect(x: 332, y: 28, width: 152, height: 132),
                         xRadius: 28, yRadius: 28).fill()
            Self.menuMark.draw(in: NSRect(x: 348, y: 46, width: 120, height: 96))
            return true
        }
        if workspace.setIcon(icon, forFile: launcher.path, options: []) {
            if let digest = fingerprint() {
                defaults.set(digest, forKey: key)
            } else {
                message = "Could not verify the Dock icon. Future changes require manual review."
            }
        } else {
            message = "Could not update the Dock icon for " + deck.title
        }
    }

    func revealDockApps() {
        refreshDockIcons()
        let folder = Bundle.main.bundleURL.deletingLastPathComponent()
        NSWorkspace.shared.activateFileViewerSelecting(DockTarget.allCases.map { folder.child($0.launcher) })

    }
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool { if started { show() }; return true }
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply { busy ? .terminateCancel : .terminateNow }
    @objc func quit() { NSApp.terminate(nil) }
    @objc func show() {
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }
    @objc func syncNow() { show(); if ready { run("sync") } }
    @objc func terminated(_ event: Notification) {
        guard automatic, let app = event.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
              [app.bundleIdentifier, app.localizedName, app.executableURL?.path].compactMap({ $0 }).contains(where: isDJProcess) else { return }
        schedule.closed(at: Date())
    }

    func tick() {
        guard automatic, ready, NSApp.modalWindow == nil else { return }
        let running = NSWorkspace.shared.runningApplications.contains { app in
            [app.bundleIdentifier, app.localizedName, app.executableURL?.path].compactMap { $0 }.contains(where: isDJProcess)
        }
        guard schedule.take(at: Date(), available: !running) else { return }
        defaults.set(schedule.lastNight, forKey: "night")
        run("automatic")
    }

    @objc func openRB() { launch("rekordbox") }
    @objc func openT3() { launch("Traktor Pro 3") }
    @objc func openT4() { launch("Traktor Pro 4") }

    func launch(_ title: String) {
        if let url = defaults.url(forKey: "app-" + title),
           let active = NSWorkspace.shared.runningApplications.first(where: { $0.bundleURL?.path == url.path }) {
            active.activate(options: [.activateIgnoringOtherApps])
            return
        }
        show()
        guard !busy, NSApp.modalWindow == nil else { NSSound.beep(); return }
        guard !repo.isEmpty else { message = "Choose a shared repository first."; return }
        if (title == "Traktor Pro 3" && t3.isEmpty) || (title == "Traktor Pro 4" && t4.isEmpty) {
            message = "Choose the matching Traktor root first."
            return
        }
        let key = "app-" + title
        var target = defaults.url(forKey: key)
        if (target.map({ !fm.fileExists(atPath: $0.path) }) ?? true) || NSEvent.modifierFlags.contains(.option) {
            let panel = NSOpenPanel()
            panel.directoryURL = URL(fileURLWithPath: "/Applications")
            panel.allowedContentTypes = [.applicationBundle]
            panel.message = "Choose " + title + " to open after a successful pull."
            guard panel.runModal() == .OK, let url = panel.url else { return }
            let expected = title == "rekordbox" ? "rekordbox" : "traktor"
            guard url.lastPathComponent.lowercased().contains(expected) else {
                message = "Choose the matching DJ application."
                return
            }
            defaults.set(url, forKey: key)
            if let deck = DockTarget.allCases.first(where: { $0.title == title }) {
                updateDockIcon(deck)
            }
            target = url
        }
        if let target = target { run("launch", opening: target) }
    }

    func save() {
        automatic = false
        defaults.set(repo, forKey: "repo")
        defaults.set(library, forKey: "library")
        defaults.set(t3, forKey: "t3")
        defaults.set(t4, forKey: "t4")
        defaults.set(folders, forKey: "media")
        history = []
        message = "Setup changed. Check both Macs before syncing."
        failed = false
    }
    func choose(_ kind: String) {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.prompt = "Choose"
        panel.message = kind
        guard panel.runModal() == .OK, let path = panel.url?.path else { return }
        if kind == "Shared repository" { repo = path }
        else if kind == "rekordbox" { library = path }
        else if kind == "Traktor Pro 3" { t3 = path }
        else if kind == "Traktor Pro 4" { t4 = path }
        else if !folders.contains(path) { folders.append(path) }
        save()
    }
    func run(_ command: String, id: String? = nil, opening: URL? = nil) {
        guard ready else { return }
        if let id = id {
            let alert = NSAlert()
            alert.messageText = "Restore all libraries and all media?"
            alert.informativeText = "Replace local folders with snapshot " + id + ". Previous folders will remain beside them as backups."
            alert.addButton(withTitle: "Cancel")
            alert.addButton(withTitle: "Restore")
            guard alert.runModal() == .alertSecondButtonReturn else { return }
        }
        if command == "restore" { automatic = false }
        busy = true
        failed = false
        message = "Checking setup…"
        history = []
        let engine = Sync(repo: URL(fileURLWithPath: repo), local: URL(fileURLWithPath: library),
                          state: fm.homeDirectoryForCurrentUser.child("Library/Application Support/RBSync"),
                          media: folders.map { URL(fileURLWithPath: $0) },
                          traktor3: t3.isEmpty ? nil : URL(fileURLWithPath: t3),
                          traktor4: t4.isEmpty ? nil : URL(fileURLWithPath: t4), report: { line in
            DispatchQueue.main.async {
                if command == "history" { self.history.append(line) }
                else { self.message = line }
            }
        })
        DispatchQueue.global(qos: .userInitiated).async {
            do {
                try engine.execute([command] + (id.map { [$0] } ?? []))
                if opening != nil { try engine.check() }
                DispatchQueue.main.async {
                    if let target = opening {
                        NSWorkspace.shared.openApplication(at: target, configuration: .init()) { _, error in
                            DispatchQueue.main.async {
                                self.busy = false
                                self.failed = error != nil
                                self.message = error?.localizedDescription ?? "Opened " + target.lastPathComponent
                            }
                        }
                        return
                    }
                    if command == "history" { self.message = "Snapshots: " + String(self.history.count) }
                    self.busy = false
                }
            } catch {
                DispatchQueue.main.async {
                    self.message = (error as? Failure)?.message ?? error.localizedDescription
                    self.failed = true
                    self.busy = false
                    if command == "automatic" {
                        self.item.button?.toolTip = self.message
                        self.show()
                    }
                }
            }
        }
    }
}

struct Dashboard: View {
    @ObservedObject var model: Desktop
    @State private var history = false

    func row(_ title: String, _ path: String, _ icon: String) -> some View {
        HStack(spacing: 7) {
            Image(systemName: icon).foregroundColor(.accentColor).frame(width: 17)
            Text(title == "Shared repository" ? "NAS" : title)
                .fontWeight(.medium).frame(width: 90, alignment: .leading)
            Button { model.choose(title) } label: {
                HStack(spacing: 4) {
                    Text(path.isEmpty ? "Choose folder…" : (path as NSString).abbreviatingWithTildeInPath)
                        .lineLimit(1).truncationMode(.middle).frame(maxWidth: .infinity, alignment: .leading)
                    Image(systemName: "folder").foregroundColor(.accentColor)
                }.contentShape(Rectangle())
            }.buttonStyle(.plain).foregroundColor(.secondary).help(path.isEmpty ? "Choose folder" : path)
            if title.hasPrefix("Traktor") && !path.isEmpty {
                Button {
                    if title == "Traktor Pro 3" { model.t3 = "" } else { model.t4 = "" }
                    model.save()
                } label: { Image(systemName: "xmark.circle") }.buttonStyle(.plain).help("Clear profile")
            }
            if title == "Shared repository" {
                Button("Initialize") { model.run("init") }.disabled(!model.ready)
            } else {
                Button("Pull & Open") { model.launch(title) }
                    .disabled(path.isEmpty || !model.ready)
                    .help("Option-click to choose another app")
            }
        }.frame(height: 27)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 5) {
                Button("Sync Now") { model.run("sync") }.buttonStyle(.borderedProminent)
                Button("Pull") { model.run("pull") }
                Button("Publish") { model.run("push") }
                Button("Status") { model.run("status") }
                Spacer()
                Toggle("DJ icons", isOn: $model.useDJIcons)
                    .help("Use installed DJ app icons with a sync badge. Turn off to remove custom Finder icons before strict signature checks.")
                Button("Dock Apps…") { model.revealDockApps() }
                    .help("Reveal launchers in Finder. Drag them to your Dock.")
                    .disabled(model.busy)
            }
            Divider()
            VStack(spacing: 0) {
                row("Shared repository", model.repo, "externaldrive")
                row("rekordbox", model.library, "music.note.list")
                row("Traktor Pro 3", model.t3, "record.circle")
                row("Traktor Pro 4", model.t4, "record.circle")
            }
            Divider()
            HStack {
                Picker("", selection: $history) {
                    Text("Media (\(model.folders.count))").tag(false)
                    Text("History").tag(true)
                }.labelsHidden().pickerStyle(.segmented).frame(width: 192)
                    .onChange(of: history) { if $0 { model.run("history") } }
                Spacer()
                if history {
                    Button("Refresh") { model.run("history") }.disabled(!model.ready)
                } else {
                    Button("Add Folder…") { model.choose("Media folder") }
                }
            }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 4) {
                    if history {
                        ForEach(model.history, id: \.self) { line in
                            HStack {
                                Text(String(line.prefix(8))).font(.caption.monospaced()).help(line)
                                Text(String(line.dropFirst(36))).foregroundColor(.secondary)
                                Spacer()
                                Button("Restore…") { model.run("restore", id: String(line.prefix(36))) }
                            }
                        }
                    } else {
                        if model.folders.isEmpty { Text("No shared media folders").foregroundColor(.secondary) }
                        ForEach(model.folders, id: \.self) { path in
                            HStack {
                                Label(path, systemImage: "folder").lineLimit(1).truncationMode(.middle).help(path)
                                Spacer()
                                Button { model.folders.removeAll { $0 == path }; model.save() } label: {
                                    Image(systemName: "minus.circle")
                                }.buttonStyle(.plain).help("Remove from setup")
                            }
                        }
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }
            Toggle("Auto-publish on quit and at 03:00", isOn: $model.automatic).disabled(!model.ready)
            Divider()
            HStack(spacing: 6) {
                if model.busy { ProgressView().controlSize(.small) }
                else { Image(systemName: model.failed ? "exclamationmark.triangle.fill" : "info.circle").foregroundColor(model.failed ? .orange : .secondary) }
                Text(model.message).font(.caption).lineLimit(2).textSelection(.enabled).help(model.message)
            }.frame(height: 30, alignment: .leading)
        }
        .onChange(of: model.history.isEmpty) { if $0 && !model.busy { history = false } }
        .disabled(model.busy).controlSize(.small).font(.system(size: 12))
        .padding(12).frame(minWidth: 475, idealWidth: 520, minHeight: 355, idealHeight: 385)
    }
}
