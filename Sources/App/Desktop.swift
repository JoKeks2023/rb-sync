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
        window.appearance = NSAppearance(named: .darkAqua)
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

private enum Graphite {
    static func rgb(_ value: Int) -> Color {
        Color(.sRGB, red: Double(value >> 16) / 255,
              green: Double((value >> 8) & 255) / 255, blue: Double(value & 255) / 255)
    }
    static let canvas = rgb(0x222528)
    static let panel = rgb(0x303337)
    static let bar = rgb(0x292c2f)
    static let line = rgb(0x17191b)
    static let text = rgb(0xe2e4e6)
    static let muted = rgb(0xb6bcc1)
    static let amber = rgb(0xffad48)
}

private struct UtilityButton: ButtonStyle {
    @Environment(\.isEnabled) private var enabled
    var primary = false
    var selected = false

    func makeBody(configuration: Configuration) -> some View {
        let face = primary ? Graphite.rgb(0xefa543) : selected ? Graphite.canvas : Graphite.rgb(0x41454a)
        let ink = primary ? Graphite.line : selected ? Graphite.amber : Graphite.text
        return configuration.label
            .font(.system(size: 12, weight: .semibold)).lineLimit(1)
            .foregroundColor(ink)
            .padding(.horizontal, 9).frame(minHeight: 23)
            .background(face)
            .overlay(alignment: .top) {
                Rectangle().fill(selected ? Graphite.amber : Color.white.opacity(0.13))
                    .frame(height: selected ? 3 : 1)
            }
            .overlay(Rectangle().strokeBorder(Graphite.line, lineWidth: configuration.isPressed ? 2 : 1))
            .opacity(enabled ? 1 : 0.55)
            .contentShape(Rectangle())
    }
}

struct Dashboard: View {
    @ObservedObject var model: Desktop
    @State private var history = false
    private var version: String {
        let info = Bundle.main.infoDictionary
        let release = info?["CFBundleShortVersionString"] as? String ?? "dev"
        let build = info?["CFBundleVersion"] as? String ?? "–"
        return "v" + release + " (" + build + ")"
    }

    private var header: some View {
        HStack(spacing: 8) {
            Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 30, height: 30)
                .accessibilityHidden(true)
            Text("RB Sync").font(.system(size: 19, weight: .bold)).foregroundColor(.white)
            Text(version).font(.system(size: 11, weight: .medium, design: .monospaced))
                .foregroundColor(Graphite.muted)
            Spacer()
            Rectangle().fill(model.failed ? Color.red : Graphite.amber).frame(width: 7, height: 7)
            Text(model.busy ? "WORKING" : model.failed ? "CHECK STATUS" : model.repo.isEmpty ? "SETUP" : "IDLE")
                .tracking(0.7).font(.system(size: 10, weight: .semibold))
        }
        .padding(.horizontal, 12).frame(height: 40).background(Graphite.rgb(0x36393c))
    }

    private var commands: some View {
        HStack(spacing: 4) {
            HStack(spacing: 4) {
                Button("Sync Now") { model.run("sync") }.buttonStyle(UtilityButton(primary: true))
                Button("Pull") { model.run("pull") }
                Button("Publish") { model.run("push") }
                Button("Status") { model.run("status") }
                Button("Verify") { model.run("verify") }.help("Check all local and NAS files with SHA-256 and compare device receipts")
            }.disabled(!model.ready)
            Spacer(minLength: 4)
            Button("Dock Apps…") { model.revealDockApps() }
                .help("Reveal launchers in Finder. Drag them to your Dock.")
        }.padding(.horizontal, 8).frame(height: 34).background(Graphite.bar)
    }

    private func row(_ title: String, _ path: String, _ icon: String) -> some View {
        HStack(spacing: 7) {
            Image(systemName: icon).foregroundColor(Graphite.muted).frame(width: 16)
            Text(title == "Shared repository" ? "NAS" : title)
                .fontWeight(.medium).frame(width: 85, alignment: .leading)
            Rectangle().fill(Graphite.line).frame(width: 1)
            Button { model.choose(title) } label: {
                HStack(spacing: 5) {
                    Text(path.isEmpty ? "Choose folder…" : (path as NSString).abbreviatingWithTildeInPath)
                        .lineLimit(1).truncationMode(.middle).frame(maxWidth: .infinity, alignment: .leading)
                    Image(systemName: "folder").foregroundColor(Graphite.amber)
                }.frame(height: 25).contentShape(Rectangle())
            }
            .buttonStyle(.plain).foregroundColor(path.isEmpty ? Graphite.amber : Graphite.text)
            .accessibilityLabel("Choose " + title + " folder").help(path.isEmpty ? "Choose folder" : path)
            if title.hasPrefix("Traktor") && !path.isEmpty {
                Button {
                    if title == "Traktor Pro 3" { model.t3 = "" } else { model.t4 = "" }
                    model.save()
                } label: { Image(systemName: "xmark.circle") }
                    .buttonStyle(.plain).help("Clear profile").accessibilityLabel("Clear " + title)
            }
            if title == "Shared repository" {
                Button { model.run("init") } label: { Text("Initialize").frame(width: 78) }.disabled(!model.ready)
            } else {
                Button { model.launch(title) } label: { Text("Pull & Open").frame(width: 78) }
                    .disabled(path.isEmpty || !model.ready)
                    .help("Option-click to choose another app")
            }
        }
        .padding(.horizontal, 7).frame(height: 29)
        .overlay(alignment: .top) { Graphite.line.frame(height: 1) }
    }

    private var setup: some View {
        VStack(spacing: 0) {
            HStack(spacing: 7) {
                Graphite.amber.frame(width: 3, height: 10)
                Text("LIBRARIES").tracking(1).font(.system(size: 11, weight: .bold))
                Spacer()
                Toggle("DJ icons", isOn: $model.useDJIcons)
                    .help("Use installed DJ app icons with a sync badge. Turn off to remove custom Finder icons before strict signature checks.")
            }
            .padding(.horizontal, 9).frame(height: 25).background(Graphite.rgb(0x45494d))
            .overlay(alignment: .top) { Graphite.rgb(0x606469).frame(height: 1) }
            row("Shared repository", model.repo, "externaldrive")
            row("rekordbox", model.library, "music.note.list")
            row("Traktor Pro 3", model.t3, "record.circle")
            row("Traktor Pro 4", model.t4, "record.circle")
        }.background(Graphite.panel).border(Graphite.line)
    }

    private var libraryList: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                Button { history = false } label: {
                    Text("Media (\(model.folders.count))").frame(height: 29)
                }.buttonStyle(UtilityButton(selected: !history))
                Button {
                    history = true
                    model.run("history")
                } label: { Text("History").frame(height: 29) }
                    .buttonStyle(UtilityButton(selected: history)).disabled(!model.ready)
                Spacer()
                if history {
                    Button("Refresh") { model.run("history") }.disabled(!model.ready).padding(.trailing, 5)
                } else {
                    Button("Add Folder…") { model.choose("Media folder") }.padding(.trailing, 5)
                }
            }.background(Graphite.bar)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 5) {
                    if history {
                        if model.history.isEmpty && !model.busy {
                            Text("No snapshots loaded").foregroundColor(Graphite.muted)
                        }
                        ForEach(model.history, id: \.self) { line in
                            HStack {
                                Text(String(line.prefix(8))).font(.caption.monospaced()).help(line)
                                Text(String(line.dropFirst(36))).foregroundColor(Graphite.muted)
                                Spacer()
                                Button("Restore…") { model.run("restore", id: String(line.prefix(36))) }
                            }
                        }
                    } else {
                        if model.folders.isEmpty {
                            Text("No shared media folders").foregroundColor(Graphite.muted)
                        }
                        ForEach(model.folders, id: \.self) { path in
                            HStack {
                                Image(systemName: "folder").foregroundColor(Graphite.amber)
                                Text(path).lineLimit(1).truncationMode(.middle).help(path)
                                Spacer()
                                Button { model.folders.removeAll { $0 == path }; model.save() } label: {
                                    Image(systemName: "minus.circle")
                                }.buttonStyle(.plain).help("Remove from setup").accessibilityLabel("Remove " + path)
                            }
                        }
                    }
                }.frame(maxWidth: .infinity, alignment: .leading).padding(8)
            }.frame(minHeight: 42)
        }.background(Graphite.panel).border(Graphite.line)
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            Graphite.line.frame(height: 1)
            VStack(spacing: 0) {
                commands
                VStack(alignment: .leading, spacing: 7) {
                    setup
                    libraryList
                    Toggle("Auto-publish on quit and at 03:00", isOn: $model.automatic).disabled(!model.ready)
                }.padding(8)
            }.disabled(model.busy)
            Graphite.line.frame(height: 1)
            HStack(spacing: 7) {
                if model.busy { ProgressView().controlSize(.small) }
                else { Image(systemName: model.failed ? "exclamationmark.triangle.fill" : "info.circle").foregroundColor(Graphite.amber) }
                Text(model.message).font(.system(size: 11)).fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled).help(model.message)
            }
            .padding(.horizontal, 10).padding(.vertical, 6)
            .frame(maxWidth: .infinity, minHeight: 32, alignment: .leading)
            .background(Graphite.bar)
        }
        .buttonStyle(UtilityButton()).controlSize(.small).font(.system(size: 12))
        .foregroundColor(Graphite.text).accentColor(Graphite.amber)
        .background(Graphite.canvas).preferredColorScheme(.dark)
        .frame(minWidth: 475, idealWidth: 540, minHeight: 400, idealHeight: 434)
    }
}
