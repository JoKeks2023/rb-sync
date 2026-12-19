import SwiftUI
import AppKit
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
    @Published var repo = UserDefaults.standard.string(forKey: "repo") ?? ""
    @Published var library = UserDefaults.standard.string(forKey: "library") ?? fm.homeDirectoryForCurrentUser.child("Library/Pioneer/rekordbox").path
    @Published var t3 = UserDefaults.standard.string(forKey: "t3") ?? ""
    @Published var t4 = UserDefaults.standard.string(forKey: "t4") ?? ""
    @Published var folders = UserDefaults.standard.stringArray(forKey: "media") ?? []
    @Published var busy = false
    @Published var message = "Choose a shared folder to get started."
    @Published var failed = false
    @Published var history = [String]()
    @Published var automatic = UserDefaults.standard.bool(forKey: "automatic") {
        didSet {
            defaults.set(automatic, forKey: "automatic")
            if !automatic { schedule.due = nil }
        }
    }
    var schedule = AutoPublish(lastNight: UserDefaults.standard.object(forKey: "night") as? Date)
    var window: NSWindow!
    var item: NSStatusItem!
    var ready: Bool { !busy && !repo.isEmpty }

    func applicationDidFinishLaunching(_ notification: Notification) {
        window = NSWindow(contentViewController: NSHostingController(rootView: Dashboard(model: self)))
        window.title = "RB Sync"
        window.isReleasedWhenClosed = false
        window.center()
        item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        item.button?.image = NSImage(systemSymbolName: "waveform.circle", accessibilityDescription: "RB Sync")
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
        show()
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(terminated(_:)),
            name: NSWorkspace.didTerminateApplicationNotification, object: nil)
        Timer.scheduledTimer(withTimeInterval: 10, repeats: true) { [weak self] _ in self?.tick() }
        if ready { run("status") }
    }
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool { show(); return true }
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
        show()
        guard ready else { return }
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
    func row(_ title: String, _ path: String, _ icon: String) -> some View {
        HStack(spacing: 14) {
            Image(systemName: icon).foregroundColor(.accentColor).font(.title2).frame(width: 28)
            VStack(alignment: .leading, spacing: 4) {
                Text(title).fontWeight(.medium)
                Text(path.isEmpty ? (title.hasPrefix("Traktor") ? "Optional · Select Root Directory" : "Choose the shared NAS folder") : path)
                    .foregroundColor(.secondary).font(.caption).lineLimit(1).truncationMode(.middle).help(path)
            }
            Spacer()
            if title.hasPrefix("Traktor") && !path.isEmpty {
                Button("Clear") {
                    if title == "Traktor Pro 3" { model.t3 = "" } else { model.t4 = "" }
                    model.save()
                }
            }
            if title != "Shared repository" && !path.isEmpty {
                Button("Pull & Open") { model.launch(title) }
                    .disabled(!model.ready)
                    .help("Pull first, then launch. Option-click to change the application.")
            }
            Button("Choose…") { model.choose(title) }
        }.padding(8)
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 14) {
                Image(systemName: "waveform").font(.largeTitle).foregroundColor(.white)
                    .frame(width: 56, height: 56).background(LinearGradient(colors: [.indigo,.blue], startPoint: .topLeading, endPoint: .bottomTrailing))
                    .cornerRadius(14)
                VStack(alignment: .leading, spacing: 4) {
                    Text("DJ setup").font(.title.bold())
                    Text("Close rekordbox and Traktor on both Macs before syncing.").foregroundColor(.secondary)
                }
                Spacer()
                Button("Sync Now") { model.run("sync") }.buttonStyle(.borderedProminent).controlSize(.large).disabled(!model.ready)
            }
            GroupBox {
                row("Shared repository", model.repo, "externaldrive.connected.to.line.below")
                Divider()
                row("rekordbox", model.library, "music.note.list")
                Divider()
                row("Traktor Pro 3", model.t3, "record.circle")
                Divider()
                row("Traktor Pro 4", model.t4, "record.circle")
            }.disabled(model.busy)
            HStack {
                Text("Shared media folders").font(.headline)
                Spacer()
                Button("Add Folder…") { model.choose("Media folder") }
            }.disabled(model.busy)
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    if model.folders.isEmpty { Text("Library only. Add music folders with matching names on both Macs.").foregroundColor(.secondary) }
                    ForEach(model.folders, id: \.self) { path in
                        HStack {
                            Label(path, systemImage: "folder.fill").lineLimit(1).truncationMode(.middle)
                            Spacer()
                            Button { model.folders.removeAll { $0 == path }; model.save() } label: { Image(systemName: "minus.circle") }.buttonStyle(.plain).help("Remove from setup")
                        }
                    }
                    ForEach(model.history, id: \.self) { line in
                        HStack {
                            Text(line).font(.caption.monospaced())
                            Spacer()
                            Button("Restore…") { model.run("restore", id: String(line.prefix(36))) }
                        }
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }.disabled(model.busy)
            Toggle("Auto-publish after quitting DJ apps and nightly at 03:00", isOn: $model.automatic)
                .disabled(!model.ready)
                .help("Keep RB Sync running. Checks this Mac only. Requires a previous manual sync.")
            Divider()
            HStack {
                if model.busy { ProgressView().controlSize(.small) }
                else { Image(systemName: model.failed ? "exclamationmark.triangle.fill" : "info.circle").foregroundColor(model.failed ? .orange : .secondary) }
                Text(model.message).font(.callout).textSelection(.enabled)
            }
            HStack {
                Button("Initialize…") { model.run("init") }
                Button("Status") { model.run("status") }
                Button("History") { model.run("history") }
                Spacer()
                Button("Pull") { model.run("pull") }
                Button("Publish") { model.run("push") }
            }.disabled(!model.ready)
        }.padding(26).frame(minWidth: 650, idealWidth: 710, minHeight: 660, idealHeight: 700)
    }
}
