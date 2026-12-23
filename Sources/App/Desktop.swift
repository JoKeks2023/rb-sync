import RBSyncCore
import SwiftUI
import AppKit
import Network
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
    let defaults = Profile.defaults
    @Published var useDJIcons = Profile.defaults.bool(forKey: "useDJIcons") {
        didSet {
            defaults.set(useDJIcons, forKey: "useDJIcons")
            refreshDockIcons()
        }
    }
    @Published var repo = Profile.defaults.string(forKey: "repo") ?? ""
    @Published var library = Profile.defaults.string(forKey: "library") ?? Profile.library
    @Published var t3 = Profile.defaults.string(forKey: "t3") ?? ""
    @Published var t4 = Profile.defaults.string(forKey: "t4") ?? ""
    @Published var folders = Profile.defaults.stringArray(forKey: "media") ?? []
    @Published var progress: TransferProgress?
    @Published var transferControl: TransferControl?
    @Published var transferPaused = false
    @Published var stopping = false
    private var lastProgress = Date()
    @Published var stalled = false

    func controlTransfer(stop: Bool) {
        guard let control = transferControl else { return }
        guard control.request(pause: !stop && !transferPaused, stop: stop) else {
            transferControl = nil
            return
        }
        stopping = stop
        transferPaused = !stop && !transferPaused
        stalled = false
        lastProgress = Date()
    }

    private func log(_ command: String, _ error: Error? = nil) {
        var list = defaults.stringArray(forKey: "transferEvents") ?? []
        list.append(TransferDiagnostics.event(command: command, phase: progress?.phase, error: error))
        defaults.set(Array(list.suffix(64)), forKey: "transferEvents")
    }

    func showDiagnostics() {
        let alert = NSAlert()
        alert.messageText = "Local diagnostics"
        alert.informativeText = "Last 64 operations · UTC · newest first. Stored on this Mac only."
        let view = NSScrollView(frame: NSRect(x: 0, y: 0, width: 478, height: 245))
        view.hasVerticalScroller = true
        let text = NSTextView(frame: view.contentView.bounds)
        text.isEditable = false
        text.isVerticallyResizable = true
        text.autoresizingMask = [.width]
        text.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
        let list = defaults.stringArray(forKey: "transferEvents") ?? []
        text.string = list.isEmpty ? "No events yet." : list.reversed().joined(separator: "\n")
        view.documentView = text
        alert.accessoryView = view
        alert.addButton(withTitle: "Close")
        alert.addButton(withTitle: "Clear log")
        if alert.runModal() == .alertSecondButtonReturn { defaults.removeObject(forKey: "transferEvents") }
    }

    @Published var busy = false {
        didSet {
            if !busy {
                progress = nil
                transferControl = nil
                transferPaused = false
                stopping = false
                stalled = false
                pendingSSD = ssd != nil && ExternalSSD.interrupted(activeState)
                if pendingSSD && diskName == nil { message = "Transfer paused. Reconnect the original SSD to resume." }
            }
            updateStatusIcon()
        }
    }
    @Published var message = "Choose a shared folder to get started." {
        didSet { item?.button?.toolTip = message }
    }
    @Published var failed = false { didSet { updateStatusIcon() } }
    @Published var history = [String]()
    @Published var automatic = Profile.defaults.bool(forKey: "automatic") {
        didSet {
            defaults.set(automatic, forKey: "automatic")
            if !automatic { schedule.due = nil; defaults.removeObject(forKey: "queuedPublish"); defaults.removeObject(forKey: "publishDue") }
        }
    }
    var schedule = AutoPublish(lastNight: Profile.defaults.object(forKey: "night") as? Date)
    var pending: DockTarget?
    var started = false
    var window: NSWindow!
    var item: NSStatusItem!
    var ready: Bool { !busy && !showRemoteSetup && (!folderMode || !repo.isEmpty) }
    @Published var cloud = Profile.defaults.data(forKey: "cloudAccount").flatMap {
        try? JSONDecoder().decode(CloudAccount.self, from: $0)
    }
    @Published var rclone = Profile.defaults.data(forKey: "rcloneAccount").flatMap {
        try? JSONDecoder().decode(RcloneAccount.self, from: $0)
    }
    @Published var ssd = Profile.defaults.data(forKey: "externalSSD").flatMap {
        try? JSONDecoder().decode(ExternalSSD.self, from: $0)
    }
    @Published var diskName: String?
    @Published var syncOnConnect = Profile.defaults.bool(forKey: "syncOnConnect") {
        didSet { defaults.set(syncOnConnect, forKey: "syncOnConnect") }
    }
    private var diskCheck = UUID()
    @Published var pendingSSD = false
    private var waitingForResume = false

    func forgetSSD() {
        let alert = NSAlert()
        alert.messageText = "Forget the interrupted transfer?"
        alert.informativeText = "Partial files stay on disk. A new transfer will start from scratch. Published versions and local libraries are unchanged."
        alert.addButton(withTitle: "Cancel")
        alert.addButton(withTitle: "Forget")
        if alert.runModal() == .alertSecondButtonReturn { run("forgetSSD") }
    }

    private var waitingForDiskSync = false

    func selectSSD() {
        guard canSwitch() else { return }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.directoryURL = URL(fileURLWithPath: "/Volumes")
        panel.message = "Gig Mac: create an empty RB-Sync folder on the SSD. Studio Mac: select that same folder."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let create = !fm.fileExists(atPath: url.child("repository.json").path)
        if create {
            let alert = NSAlert()
            alert.messageText = "Create a new SSD repository?"
            alert.informativeText = url.path + "\nOnly initialize on the source Mac. No music is copied until you publish."
            alert.addButton(withTitle: "Cancel")
            alert.addButton(withTitle: "Create")
            guard alert.runModal() == .alertSecondButtonReturn else { return }
        }
        do {
            let device = try ExternalSSD.select(url, initialize: create)
            probeID = UUID()
            probing = false
            defaults.set(try JSONEncoder().encode(device), forKey: "externalSSD")
            diskName = nil
            ssd = device
            save()
            refreshDisk()
            message = create ? "SSD ready. Check your libraries and media, then Publish." : "SSD selected. Check your local destinations, then Pull."
        } catch { storageError(error) }
    }

    private func storageError(_ error: Error) {
        failed = true
        message = (error as? Failure)?.message ?? error.localizedDescription
    }

    func leaveSSD() {
        guard canSwitch() else { return }
        defaults.removeObject(forKey: "externalSSD")
        diskCheck = UUID()
        diskName = nil
        waitingForResume = false
        pendingSSD = false
        ssd = nil
        save()
        if share == nil { discover() } else { refreshConnection() }
    }

    @objc func diskEvent(_ notification: Notification) {
        if notification.name == NSWorkspace.didUnmountNotification,
           let url = notification.userInfo?[NSWorkspace.volumeURLUserInfoKey] as? URL,
           url.lastPathComponent == diskName {
            diskName = nil
        }
        refreshDisk()
    }

    func refreshDisk() {
        guard let device = ssd else { return }
        let token = UUID()
        diskCheck = token
        DispatchQueue.global(qos: .utility).async {
            let result = Result { try device.location() }
            DispatchQueue.main.async {
                guard self.diskCheck == token else { return }
                let previous = self.diskName
                self.diskName = try? result.get().disk.lastPathComponent
                if self.message == "Checking external SSD…" {
                    self.message = self.diskName == nil ? "Connect the original SSD." : "SSD connected."
                }
                self.pendingSSD = ExternalSSD.interrupted(self.activeState)
                if self.diskName == nil {
                    self.waitingForResume = false
                    if self.pendingSSD { self.message = "Transfer paused. Reconnect the original SSD to resume." }
                    self.waitingForDiskSync = false
                } else if previous == nil && self.pendingSSD {
                    if ExternalSSD.manuallyStopped(self.activeState) {
                        self.waitingForResume = false
                        self.message = "Stopped copy · choose Resume to continue."
                        self.updateStatusIcon()
                        return
                    }
                    self.waitingForResume = true
                    self.waitingForDiskSync = false
                    self.message = "SSD transfer waiting for DJ apps to close."
                    self.tick()
                } else if previous == nil && self.syncOnConnect && !self.busy {
                    self.waitingForDiskSync = true
                    self.tick()
                }
                self.updateStatusIcon()
            }
        }
    }

    func importSSD() {
        guard let device = ssd, ready else { return }
        do { run("restore", id: try device.latest().uuidString) }
        catch { storageError(error) }
    }

    func ejectSSD() {
        guard let device = ssd, canSwitch() else { return }
        waitingForDiskSync = false
        busy = true
        message = "Ejecting SSD…"
        DispatchQueue.global(qos: .userInitiated).async {
            let result = Result {
                let disk = try device.location().disk
                try NSWorkspace.shared.unmountAndEjectDevice(at: disk)
            }
            DispatchQueue.main.async {
                self.busy = false
                switch result {
                case .success:
                    self.diskCheck = UUID()
                    self.diskName = nil
                    self.failed = false
                    self.message = "SSD ejected. Safe to unplug."
                case .failure(let error): self.storageError(error)
                }
                self.updateStatusIcon()
            }
        }
    }

    var folderMode: Bool { ssd == nil && cloud == nil && rclone == nil }

    @Published var showRemoteSetup = false

    func setupRclone() {
        guard canSwitch() else { return }
        probeID = UUID()
        probing = false
        showRemoteSetup = true
    }

    func acceptRclone(_ account: RcloneAccount) {
        let previous = rclone
        cloud?.forget()
        cloud = nil
        defaults.removeObject(forKey: "cloudAccount")
        rclone = account
        defaults.set(try? JSONEncoder().encode(account), forKey: "rcloneAccount")
        previous?.forget()
        save()
        message = "Repository connected. Check Status before syncing."
    }

    private var baseState: URL { Profile.state }
    private var activeState: URL { ssd.map { baseState.child($0.directory) } ?? rclone.map { baseState.child($0.directory) } ?? cloud.map { baseState.child($0.directory) } ?? baseState }

    private func canSwitch() -> Bool {
        guard !busy, !showRemoteSetup, NSApp.modalWindow == nil else { return false }
        if fm.fileExists(atPath: activeState.child("pending.json").path) {
            message = "Finish recovery with the current provider first."
            failed = true
            return false
        }
        return true
    }

    func disconnectCloud() {
        guard canSwitch(), !folderMode else { return }
        rclone?.forget()
        rclone = nil
        defaults.removeObject(forKey: "rcloneAccount")
        cloud?.forget()
        cloud = nil
        defaults.removeObject(forKey: "cloudAccount")
        save()
        if share == nil { discover() } else { refreshConnection() }
    }

    func pairingCode() {
        guard let root = rclone?.root ?? cloud?.root else { return }
        let alert = NSAlert()
        alert.messageText = (cloud?.drive.rawValue ?? "rclone") + " · Pair another Mac"
        alert.informativeText = rclone != nil ? "Select the same remote storage on both Macs. Save this code before disconnecting." : "Use the same account and OAuth client on both Macs. Keep this repository code private."
        let field = NSTextField(string: root)
        field.frame = NSRect(x: 0, y: 0, width: 340, height: 24)
        field.isEditable = false
        field.isSelectable = true
        alert.accessoryView = field
        alert.addButton(withTitle: "Done")
        alert.runModal()
    }

    func setupCloud(_ drive: Drive) {
        let reauth = cloud?.drive == drive && fm.fileExists(atPath: activeState.child("pending.json").path)
        guard !busy, reauth || canSwitch() else { return }
        let alert = NSAlert()
        alert.messageText = drive.rawValue + " · Beta"
        alert.informativeText = "Enter your desktop OAuth client ID. Leave the pairing code empty to create a new repository, or use the code from your first Mac. Cloud data is not end-to-end encrypted. Use test libraries."
        let client = NSTextField(), secret = NSSecureTextField(), code = NSTextField()
        client.placeholderString = "OAuth client ID"
        secret.placeholderString = "Google desktop client secret (if required)"
        code.placeholderString = "Pairing code from first Mac"
        if reauth { code.stringValue = cloud?.root ?? ""; code.isEditable = false }
        let stack = NSStackView()
        stack.orientation = .vertical
        for field in (drive == .google ? [client, secret, code] : [client, code]) {
            stack.addArrangedSubview(field)
            field.widthAnchor.constraint(equalToConstant: 340).isActive = true
        }
        stack.frame.size = stack.fittingSize
        alert.accessoryView = stack
        alert.window.initialFirstResponder = client
        alert.addButton(withTitle: "Sign In…")
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        let identifier = client.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let pairing = code.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let credential = secret.stringValue
        secret.stringValue = ""
        busy = true
        probeID = UUID()
        probing = false
        message = "Complete sign-in in your browser…"
        DispatchQueue.global(qos: .userInitiated).async {
            let result = Result { try CloudAccount.connect(drive, client: identifier, secret: credential, code: pairing) }
            DispatchQueue.main.async {
                self.busy = false
                switch result {
                case .success(let account):
                    self.cloud?.forget()
                    self.rclone?.forget()
                    self.rclone = nil
                    self.defaults.removeObject(forKey: "rcloneAccount")
                    self.cloud = account
                    self.defaults.set(try? JSONEncoder().encode(account), forKey: "cloudAccount")
                    self.save()
                    self.message = pairing.isEmpty ? "Repository created. Publish your test setup, then pair the other Mac." : "Repository connected. Check Status and Pull."
                    if pairing.isEmpty { self.pairingCode() }
                case .failure(let error):
                    self.failed = true
                    self.message = (error as? Failure)?.message ?? "Cloud connection failed. Check account and pairing code."
                }
            }
        }
    }



    @Published var share = Profile.defaults.data(forKey: "smbShare").flatMap { try? JSONDecoder().decode(SMBShare.self, from: $0) }
    @Published var connection = "Checking"
    @Published var reconnect = !Profile.defaults.bool(forKey: "disableReconnect") {
        didSet {
            defaults.set(!reconnect, forKey: "disableReconnect")
            if reconnect { refreshConnection() }
        }
    }
    private let network = NWPathMonitor()
    private var nextProbe = Date.distantPast
    private var delay = 10.0
    private var probing = false
    private var timedOut = false
    private var waiting: ((Result<URL?, Error>) -> Void)?
    private var probeID = UUID()

    private func remember(_ value: SMBShare?) {
        share = value
        defaults.set(value.flatMap { try? JSONEncoder().encode($0) }, forKey: "smbShare")
    }

    private func discover() {
        guard folderMode, !repo.isEmpty, share?.identity == nil else { return }
        let path = repo
        DispatchQueue.global().async {
            let value = SMBShare.capture(URL(fileURLWithPath: path))
            DispatchQueue.main.async {
                guard self.folderMode, self.repo == path, self.share?.identity == nil, let value = value else { return }
                self.remember(value)
                self.refreshConnection()
            }
        }
    }

    @objc func refreshConnection() {
        guard folderMode, ready, share != nil, !probing, NSApp.modalWindow == nil else { return }
        probe()
    }

    @objc func signIn() {
        guard folderMode, ready, share != nil, !probing else { return }
        busy = true
        probe(interactive: true) { _ in
            self.busy = false
            self.message = self.connection == "Connected" ? "NAS connected." : "Check the share and saved credentials in Finder."
        }
    }

    private func probe(interactive: Bool = false, completion: ((Result<URL?, Error>) -> Void)? = nil) {
        guard let config = share else { return }
        if let completion = completion { waiting = completion }
        guard !probing else {
            if timedOut { DispatchQueue.main.async { self.finishWait(.success(nil)) } }
            return
        }
        probing = true
        timedOut = false
        let token = UUID()
        probeID = token
        let mount = reconnect || interactive
        if interactive { connection = "Signing in…" }
        DispatchQueue.global(qos: .utility).async {
            let result = Result { try config.connect(interactive: interactive, mount: mount) }
            DispatchQueue.main.async {
                guard self.probeID == token else { return }
                self.probing = false
                switch result {
                case .success(let url?):
                    self.connection = "Connected"
                    self.delay = 10
                    self.nextProbe = Date().addingTimeInterval(60)
                    self.repo = url.path
                    self.defaults.set(url.path, forKey: "repo")
                case .success(nil):
                    self.connection = "Offline"
                    self.nextProbe = Date().addingTimeInterval(self.delay)
                    self.delay = min(300, self.delay * 2)
                case .failure:
                    self.connection = "Check NAS"
                    self.nextProbe = Date().addingTimeInterval(60)
                }
                self.updateStatusIcon()
                self.finishWait(result)
            }
        }
        if !interactive {
            DispatchQueue.main.asyncAfter(deadline: .now() + 8) {
                guard self.probeID == token, self.probing else { return }
                self.timedOut = true
                self.connection = "Offline"
                self.updateStatusIcon()
                self.finishWait(.success(nil))
            }
        }
    }

    private func finishWait(_ result: Result<URL?, Error>) {
        let callback = waiting
        waiting = nil
        callback?(result)
    }

    struct Opening {
        let app: URL
        let deck: DockTarget
    }

    // MARK: Music paths

    @Published var showPaths = false
    // Items that stopped the last transfer. Kept in memory only.
    @Published var problems = [FileProblem]()
    @Published var showProblems = false
    @Published var pathReports = [TrackReport]()
    @Published var exportPath = Profile.defaults.string(forKey: "rekordboxXML") ?? ""
    var exportFile: URL? {
        exportPath.isEmpty ? TrackCheck.discoverExport(in: folders.map { URL(fileURLWithPath: $0) }) : URL(fileURLWithPath: exportPath)
    }

    func setExport(_ url: URL?) {
        exportPath = url?.path ?? ""
        defaults.set(exportPath, forKey: "rekordboxXML")
        pathReports = []
    }

    func chooseExport() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.xml]
        panel.message = "Choose the collection exported by rekordbox."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        setExport(url)
        checkPaths()
    }

    private func trackCheck(_ deck: DockTarget) -> TrackCheck? {
        let synced = folders.map { URL(fileURLWithPath: $0) }
        switch deck {
        case .rb: return library.isEmpty ? nil : .rekordbox(library: URL(fileURLWithPath: library), export: exportFile, synced: synced)
        case .t3: return t3.isEmpty ? nil : .traktor(URL(fileURLWithPath: t3), title: deck.title, synced: synced)
        case .t4: return t4.isEmpty ? nil : .traktor(URL(fileURLWithPath: t4), title: deck.title, synced: synced)
        }
    }

    private func logPaths(_ report: TrackReport) {
        var list = defaults.stringArray(forKey: "transferEvents") ?? []
        list.append(TransferDiagnostics.paths(report))
        defaults.set(Array(list.suffix(64)), forKey: "transferEvents")
    }

    func checkPaths() {
        guard !busy else { return }
        let checks = DockTarget.allCases.compactMap(trackCheck)
        guard !checks.isEmpty else { message = "Choose a rekordbox or Traktor library first."; return }
        busy = true
        failed = false
        message = "Checking music paths…"
        pathReports = []
        DispatchQueue.global(qos: .userInitiated).async {
            let reports = checks.map { $0.run() }
            DispatchQueue.main.async {
                self.pathReports = reports
                reports.forEach(self.logPaths)
                self.failed = reports.contains { $0.verdict == .problems }
                self.message = reports.map { $0.app + " · " + $0.summary }.joined(separator: "\n")
                self.busy = false
            }
        }
    }

    // Returns false when the user wants to fix the paths first. Libraries are
    // already in sync at this point, so opening anyway cannot lose data.
    private func confirmPaths(_ report: TrackReport) -> Bool {
        let key = "acceptedPaths-" + report.app
        guard report.verdict == .problems, defaults.string(forKey: key) != report.problemDigest else { return true }
        show()
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "\(report.problems) of \(report.total) tracks may not load in \(report.app)"
        let states = TrackState.allCases.filter { $0.isProblem && report.counts[$0, default: 0] > 0 }
        alert.informativeText = (states.map { "\(report.counts[$0]!) · \($0.title)\n\($0.advice)" } + report.notes).joined(separator: "\n\n")
        alert.addButton(withTitle: "Show Details")
        alert.addButton(withTitle: "Open Anyway")
        alert.addButton(withTitle: "Cancel").keyEquivalent = "\u{1b}"
        alert.showsSuppressionButton = true
        alert.suppressionButton?.title = "Do not warn again about exactly these tracks"
        let choice = alert.runModal()
        if choice == .alertSecondButtonReturn {
            if alert.suppressionButton?.state == .on { defaults.set(report.problemDigest, forKey: key) }
            return true
        }
        if choice == .alertFirstButtonReturn { showPaths = true }
        return false
    }

    private func unavailable(_ command: String, opening: Opening?) {
        busy = false
        message = ssd != nil ? "Connect the original writable SSD." : "NAS offline. Check the network or use Sign In."
        if command == "automatic" { defaults.set(true, forKey: "queuedPublish") }
        guard let target = opening, let identity = ssd?.repository ?? share?.identity else { return }
        let alert = NSAlert()
        alert.messageText = ssd != nil ? "SSD unavailable" : "NAS unavailable"
        alert.informativeText = "The remote version is unknown. Open the last local setup without pulling? Changes stay on this Mac until the next successful sync."
        alert.addButton(withTitle: "Cancel")
        alert.addButton(withTitle: "Retry")
        alert.addButton(withTitle: "Open Offline")
        switch alert.runModal() {
        case .alertSecondButtonReturn: DispatchQueue.main.async { self.run(command, opening: target) }
        case .alertThirdButtonReturn: execute(command, id: nil, opening: target, offline: identity)
        default: break
        }
    }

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
        let symbol = busy ? "hourglass" : connection == "Offline" ? "network.slash" : "exclamationmark.triangle.fill"
        let offline = ssd != nil ? diskName == nil : folderMode && share != nil && connection != "Connected"
        let status = busy ? "Working" : failed ? "Needs attention" : offline ? connection : "Idle"
        button.image = busy || failed || offline ? NSImage(systemSymbolName: symbol, accessibilityDescription: status) : Self.menuMark
        button.setAccessibilityLabel("RB Sync, " + status)
        button.toolTip = offline ? (ssd == nil ? "SMB · " + connection : "SSD disconnected") : message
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
        for (title, action) in [("Open RB Sync", #selector(show)), ("Sync Now", #selector(syncNow)), ("Sign In to NAS…", #selector(signIn)), ("Pull & Open rekordbox", #selector(openRB)), ("Pull & Open Traktor 3", #selector(openT3)), ("Pull & Open Traktor 4", #selector(openT4)), ("Quit RB Sync", #selector(quit))] {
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
        for name in [NSWorkspace.didWakeNotification, NSWorkspace.didMountNotification, NSWorkspace.didUnmountNotification] {
            NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(refreshConnection), name: name, object: nil)
        }
        network.pathUpdateHandler = { [weak self] _ in
            DispatchQueue.main.async {
                self?.delay = 10
                self?.nextProbe = .distantPast
                self?.refreshConnection()
            }
        }
        network.start(queue: DispatchQueue(label: "com.jokeks2023.rbsync.network"))
        for name in [NSWorkspace.didWakeNotification, NSWorkspace.didMountNotification, NSWorkspace.didUnmountNotification] {
            NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(diskEvent(_:)), name: name, object: nil)
        }
        if ssd != nil { refreshDisk(); message = "Checking external SSD…" }
        else if share == nil { discover() } else { refreshConnection() }
        if automatic { schedule.due = defaults.object(forKey: "publishDue") as? Date }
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
        // Survives quitting or a crash before the pending publication starts.
        defaults.set(schedule.due, forKey: "publishDue")
    }

    func tick() {
        if busy, transferControl != nil, !transferPaused, Date().timeIntervalSince(lastProgress) > 90 {
            stalled = true
        }
        if Date() >= nextProbe, share != nil { refreshConnection() }
        if ssd != nil && diskName == nil {
            if pendingSSD { refreshDisk() }
            return
        }
        guard (ssd != nil || rclone == nil), ready, NSApp.modalWindow == nil else { return }
        let running = NSWorkspace.shared.runningApplications.contains { app in
            [app.bundleIdentifier, app.localizedName, app.executableURL?.path].compactMap { $0 }.contains(where: isDJProcess)
        }
        if ssd != nil && pendingSSD {
            if waitingForResume && !running { run("resumeSSD") }
            return
        }
        if waitingForDiskSync && syncOnConnect && ssd != nil && !running {
            waitingForDiskSync = false
            run("onMount")
            return
        }
        guard automatic else { return }
        let queued = defaults.bool(forKey: "queuedPublish")
        guard !running, queued || schedule.take(at: Date(), available: true) else { return }
        if folderMode && share != nil && (connection != "Connected" || probing) {
            defaults.set(true, forKey: "queuedPublish")
            return
        }
        defaults.removeObject(forKey: "queuedPublish")
        defaults.removeObject(forKey: "publishDue")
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
        guard !busy, !showRemoteSetup, NSApp.modalWindow == nil else { NSSound.beep(); return }
        guard !folderMode || !repo.isEmpty else { message = "Choose a shared repository first."; return }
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
        if let target = target, let deck = DockTarget.allCases.first(where: { $0.title == title }) {
            run("launch", opening: Opening(app: target, deck: deck))
        }
    }

    func save() {
        syncOnConnect = false
        waitingForDiskSync = false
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
        if kind == "Shared repository" {
            probeID = UUID()
            probing = false
            repo = path
            remember(SMBShare.capture(URL(fileURLWithPath: path)))
            connection = "Checking"
            nextProbe = .distantPast
        }
        else if kind == "rekordbox" { library = path }
        else if kind == "Traktor Pro 3" { t3 = path }
        else if kind == "Traktor Pro 4" { t4 = path }
        else if !folders.contains(path) { folders.append(path) }
        save()
        if kind != "Shared repository", let problem = LocalVolume.replacementProblem(URL(fileURLWithPath: path)) {
            failed = true
            message = "Publishing works, but Pull and Restore cannot replace this folder. " + problem
        }
    }
    func run(_ command: String, id: String? = nil, opening: Opening? = nil) {
        guard ready else { return }
        if let id = id {
            let alert = NSAlert()
            alert.messageText = "Restore all libraries and all media?"
            alert.informativeText = "Replace local folders with snapshot " + id + ". Previous folders will remain beside them as backups."
            alert.addButton(withTitle: "Cancel")
            if ssd != nil {
                let destinations = [library, t3, t4].filter { !$0.isEmpty } + folders
                alert.informativeText += "\n\n" + destinations.joined(separator: "\n")
            }
            alert.addButton(withTitle: "Restore")
            guard alert.runModal() == .alertSecondButtonReturn else { return }
        }
        if command == "restore" { automatic = false; syncOnConnect = false }
        if ssd != nil { waitingForDiskSync = false; waitingForResume = false }
        busy = true
        failed = false
        if folderMode, share != nil {
            message = "Checking NAS…"
            probe { result in
                switch result {
                case .success(nil): self.unavailable(command, opening: opening)
                case .failure(let error):
                    self.busy = false
                    self.failed = true
                    self.message = (error as? Failure)?.message ?? "Cannot validate NAS repository."
                case .success(.some): self.execute(command, id: id, opening: opening)
                }
            }
        } else {
            execute(command, id: id, opening: opening)
        }
    }

    private func execute(_ command: String, id: String?, opening: Opening?, offline: UUID? = nil) {
        busy = true
        message = "Checking setup…"
        problems = []
        history = []
        let provider: StorageProvider
        if let device = ssd { provider = device }
        else if let remote = rclone { provider = remote }
        else if let account = cloud { provider = account.provider() }
        else { provider = FolderStorage() }
        var engine = Sync(repo: folderMode ? URL(fileURLWithPath: repo, isDirectory: true) : activeState, local: URL(fileURLWithPath: library),
                          state: activeState,
                          media: folders.map { URL(fileURLWithPath: $0) },
                          traktor3: t3.isEmpty ? nil : URL(fileURLWithPath: t3),
                          traktor4: t4.isEmpty ? nil : URL(fileURLWithPath: t4), report: { line in
            DispatchQueue.main.async {
                if command == "history" { self.history.append(line) }
                else { self.message = line }
            }
        })
        if ssd != nil, offline == nil, !["status", "history", "forgetSSD"].contains(command) {
            let control = TransferControl()
            transferControl = control
            engine.control = control
            lastProgress = Date()
        }
        engine.progress = { update in
            DispatchQueue.main.async {
                self.lastProgress = Date()
                self.stalled = false
                self.progress = update
                let percent = update.fraction.map { " · " + String(Int(100 * $0)) + "%" } ?? ""
                self.item.button?.toolTip = update.phase + percent
            }
        }
        let operation = engine
        let tracks = opening.flatMap { trackCheck($0.deck) }
        DispatchQueue.global(qos: .userInitiated).async {
            do {
                if let identity = offline {
                    try operation.checkOffline(repository: identity)
                } else {
                    try provider.execute(operation, [command] + (id.map { [$0] } ?? []))
                }
                var paths: TrackReport?
                if opening != nil {
                    DispatchQueue.main.async {
                        // The transfer is over. Its controls and stall warning no longer apply.
                        self.transferControl = nil
                        self.stalled = false
                        self.progress = nil
                        self.message = "Checking music paths…"
                    }
                    paths = tracks?.run()
                    try operation.check()
                }
                DispatchQueue.main.async {
                    self.log(command)
                    self.transferControl = nil
                    self.progress = nil
                    if offline == nil, self.share?.identity == nil { self.discover() }
                    if ["push", "sync", "automatic"].contains(command) { self.defaults.removeObject(forKey: "queuedPublish") }
                    if let target = opening {
                        if let paths = paths {
                            self.pathReports = [paths]
                            self.logPaths(paths)
                            guard self.confirmPaths(paths) else {
                                self.failed = true
                                self.message = "Not opened · " + paths.summary
                                self.busy = false
                                return
                            }
                        }
                        NSWorkspace.shared.openApplication(at: target.app, configuration: .init()) { _, error in
                            DispatchQueue.main.async {
                                self.busy = false
                                self.failed = error != nil
                                self.message = error?.localizedDescription ?? [(offline == nil ? "Opened " : "Opened offline · ") + target.deck.title, paths?.summary]
                                    .compactMap { $0 }.joined(separator: " · ")
                            }
                        }
                        return
                    }
                    if command == "history" { self.message = "Snapshots: " + String(self.history.count) }
                    self.busy = false
                }
            } catch {
                DispatchQueue.main.async {
                    self.log(command, error)
                    if self.ssd != nil, (error as? Failure)?.code == 8, opening != nil {
                        self.unavailable(command, opening: opening)
                        return
                    }
                    self.message = (error as? Failure)?.message ?? error.localizedDescription
                    self.failed = (error as? Failure)?.code != 9
                    self.problems = (error as? Failure)?.problems ?? []
                    self.busy = false
                    // A background run only leaves the button, it opens nothing.
                    if !self.problems.isEmpty, command != "automatic", command != "onMount", self.window?.isVisible == true { self.showProblems = true }
                    if command == "automatic" {
                        self.item.button?.toolTip = self.message
                        self.show()
                    }
                }
            }
        }
    }
}

enum Graphite {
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

struct UtilityButton: ButtonStyle {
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

private struct RemoteSetup: View {
    @ObservedObject var model: Desktop
    @State private var backend = RcloneAccount.Backend.onedrive
    @State private var remote = ""
    @State private var name = "DJ Music"
    @State private var names = [String]()
    @State private var code = ""
    @State private var join = false
    @State private var folder: URL?
    @State private var notice = ""
    @State private var loading = false
    @State private var created: String?

    private var browser: Bool { backend != .existing && backend != .alias }

    private func loadNames() {
        loading = true
        notice = ""
        DispatchQueue.global(qos: .userInitiated).async {
            let result = Result { try RcloneAccount.remotes() }
            DispatchQueue.main.async {
                loading = false
                if case .success(let list) = result {
                    names = list
                    remote = list.first ?? ""
                    if list.isEmpty { notice = "No existing remotes. Choose a provider above to add one." }
                } else { notice = "Check your rclone installation and default configuration." }
            }
        }
    }

    private func connect() {
        let selection = backend
        let label = selection == .existing ? remote : name.trimmingCharacters(in: .whitespacesAndNewlines)
        let pairing = join ? code.trimmingCharacters(in: .whitespacesAndNewlines) : ""
        let directory = folder
        guard !join || !pairing.isEmpty else { notice = "Enter the code from your first Mac."; return }
        model.busy = true
        notice = browser ? "Complete sign-in in your browser. This can take up to three minutes." : "Checking storage…"
        DispatchQueue.global(qos: .userInitiated).async {
            let result = Result { try RcloneAccount.configure(selection, name: label, code: pairing, folder: directory) }
            DispatchQueue.main.async {
                model.busy = false
                switch result {
                case .success(let account):
                    model.acceptRclone(account)
                    created = account.root
                    notice = ""
                case .failure(let error):
                    notice = (error as? Failure)?.message ?? "Could not connect. Check the provider and pairing code."
                }
            }
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Image(systemName: "externaldrive.connected.to.line.below").foregroundColor(Graphite.amber)
                Text("rclone").font(.headline)
                Spacer()
                Text("BETA").foregroundColor(Graphite.amber)
            }
            Divider()
            if let value = created {
                Text("Repository connected").fontWeight(.semibold)
                Text("Keep this code private. Choose Join on your other Mac and select the same storage.")
                Text(value).font(.system(.body, design: .monospaced)).textSelection(.enabled)
                HStack {
                    Button("Copy code") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(value, forType: .string)
                    }
                    Spacer()
                    Button("Done") { model.showRemoteSetup = false }.keyboardShortcut(.defaultAction)
                }
            } else {
                Group {
                    Picker("Storage", selection: $backend) {
                        ForEach(RcloneAccount.Backend.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }.onChange(of: backend) { value in
                        notice = ""
                        if value == .existing { loadNames() }
                    }
                    if backend == .existing {
                        Picker("Remote", selection: $remote) {
                            ForEach(names, id: \.self) { Text($0).tag($0) }
                        }
                    } else {
                        TextField("Connection name", text: $name)
                    }
                    if backend == .alias {
                        Button(folder?.lastPathComponent ?? "Choose a local test folder…") {
                            let panel = NSOpenPanel()
                            panel.canChooseFiles = false
                            panel.canChooseDirectories = true
                            if panel.runModal() == .OK { folder = panel.url }
                        }
                    }
                    Picker("Repository", selection: $join) {
                        Text("Create").tag(false)
                        Text("Join").tag(true)
                    }.pickerStyle(.segmented)
                    if join { TextField("Pairing code from first Mac", text: $code) }
                    if browser {
                        Text("rclone opens your browser and uses the default drive. Login tokens stay in a private local rclone file until you disconnect. Some providers require a preconfigured remote.")
                    }
                    Text("Use test data. Publish from one Mac at a time.").foregroundColor(Graphite.amber)
                }.disabled(model.busy || loading)
                if !notice.isEmpty {
                    HStack {
                        if model.busy || loading { ProgressView().controlSize(.small) }
                        Text(notice).textSelection(.enabled)
                    }
                }
                HStack {
                    Button("Cancel") { model.showRemoteSetup = false }.keyboardShortcut(.cancelAction)
                    Spacer()
                    Button(browser ? "Sign In & Connect…" : join ? "Join" : "Create") { connect() }
                        .keyboardShortcut(.defaultAction)
                        .disabled(loading || (backend == .existing && remote.isEmpty) || (backend == .alias && folder == nil))
                }.disabled(model.busy)
            }
        }
        .font(.system(size: 12)).controlSize(.small)
        .padding(18).frame(width: 415).fixedSize(horizontal: false, vertical: true)
        .interactiveDismissDisabled(model.busy)
    }
}

private struct SyncProgressView: View {
    let value: TransferProgress

    private func size(_ bytes: UInt64) -> String {
        ByteCountFormatter.string(fromByteCount: Int64(clamping: bytes), countStyle: .file)
    }

    private var estimate: String {
        guard let seconds = value.remaining else {
            if value.fraction == 1 { return "Step complete" }
            return value.fraction == nil ? "" : "Estimating time…"
        }
        let minutes = Int(min(seconds / 60, 999999))
        if minutes >= 60 { return "≈ \(minutes / 60) h \(minutes % 60) min left in step" }
        if minutes > 0 { return "≈ \(minutes) min left in step" }
        return "≈ \(max(1, Int(seconds.rounded(.up)))) s left in step"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                Text(value.phase).fontWeight(.semibold)
                Spacer()
                Text(estimate).foregroundColor(Graphite.muted)
                if let fraction = value.fraction {
                    Text("\(Int(fraction * 100))%").foregroundColor(Graphite.amber).bold()
                }
            }
            if let fraction = value.fraction {
                ProgressView(value: fraction).tint(Graphite.amber)
            } else {
                ProgressView().progressViewStyle(.linear)
            }
            HStack {
                if value.totalFiles > 0 {
                    Text("\(value.files) / \(value.totalFiles) files")
                    Text("·  " + size(value.bytes) + " / " + size(value.totalBytes))
                } else if value.files > 0 {
                    Text("\(value.files) files · " + size(value.bytes))
                }
                Spacer()
                if value.cached > 0 { Text("\(value.cached) cached") }
                if value.bytesPerSecond > 0 && value.totalFiles > 0 {
                    Text(size(UInt64(value.bytesPerSecond)) + "/s")
                }
            }.foregroundColor(Graphite.muted)
        }
        .font(.system(size: 11)).monospacedDigit()
        .padding(.horizontal, 10).padding(.vertical, 7)
        .accessibilityElement(children: .combine)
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
            Text(model.busy ? "WORKING" : model.failed ? "CHECK STATUS" : model.folderMode && model.share != nil && model.connection == "Offline" ? "OFFLINE" : model.folderMode && model.repo.isEmpty ? "SETUP" : "IDLE")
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
                Button("Verify") { model.run("verify") }.help("Check local and stored files with SHA-256")
                Button("Paths…") { model.showPaths = true; model.checkPaths() }
                    .help("Check whether the tracks in your DJ libraries can be found on this Mac")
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
            HStack(spacing: 7) {
                Image(systemName: model.folderMode || model.ssd != nil ? "externaldrive" : "cloud")
                Menu(model.ssd != nil ? "External SSD" : model.rclone != nil ? "rclone" : model.cloud?.drive.rawValue ?? "Folder / SMB") {
                    Button("Local diagnostics…") { model.showDiagnostics() }
                    Divider()
                    Button("External SSD…") { model.selectSSD() }
                    if model.ssd != nil {
                        Button("Previous storage") { model.leaveSSD() }
                    } else {
                        Button("Folder / SMB") { model.disconnectCloud() }
                        Button("rclone…") { model.setupRclone() }
                        ForEach(Drive.allCases, id: \.self) { drive in
                            Button(drive.rawValue + "…") { model.setupCloud(drive) }
                        }
                    }
                }.frame(width: 128)
                Spacer()
                if model.ssd != nil {
                    Text(model.diskName ?? "Disconnected").lineLimit(1).truncationMode(.middle)
                    Button("Import latest…") { model.importSSD() }.disabled(model.diskName == nil)
                        .help("Replace the selected local folders from SSD and retain their previous contents as backups.")
                    Button { model.ejectSSD() } label: { Image(systemName: "eject.fill") }
                        .disabled(model.diskName == nil).help("Safely eject this disk")
                } else if !model.folderMode {
                    if let remote = model.rclone {
                        Text(remote.remote).lineLimit(1).truncationMode(.middle).help(remote.remote)
                    } else { Text("BETA").foregroundColor(Graphite.amber) }
                    Button("Pairing Code") { model.pairingCode() }
                    Button("Disconnect") { model.disconnectCloud() }
                } else {
                    Text("Storage").foregroundColor(Graphite.muted)
                }
            }.padding(.horizontal, 8).frame(height: 29)
            if model.folderMode { row("Shared repository", model.repo, "externaldrive") }
            if model.folderMode, model.share != nil {
                HStack(spacing: 8) {
                    Image(systemName: "network")
                    Text("SMB · " + model.connection).foregroundColor(Graphite.amber)
                    Spacer()
                    Toggle("Auto-reconnect", isOn: $model.reconnect)
                    Button("Sign In…") { model.signIn() }.help("Use macOS to sign in and save credentials in Keychain.")
                }.padding(.horizontal, 8).frame(height: 27)
            }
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
                    if model.ssd != nil {
                        HStack {
                            if model.pendingSSD {
                                Button("Resume") { model.run("resumeSSD") }.disabled(model.diskName == nil)
                                Button("Forget…") { model.forgetSSD() }.disabled(model.diskName == nil)
                            } else {
                                Toggle("Sync on connect", isOn: $model.syncOnConnect)
                                    .help("After a manual sync, sync both ways when the disk connects and the DJ apps are closed.")
                                Spacer()
                                Toggle("Auto-publish on quit and at 03:00", isOn: $model.automatic)
                            }
                        }
                    } else if model.rclone != nil {
                        Text("rclone beta · Publish manually from one Mac at a time.").foregroundColor(Graphite.amber)
                    } else {
                        Toggle("Auto-publish on quit and at 03:00", isOn: $model.automatic).disabled(!model.ready)
                    }
                }.padding(8)
            }.disabled(model.busy)
            Graphite.line.frame(height: 1)
            if model.busy, model.transferControl != nil {
                HStack(spacing: 6) {
                    Text(model.stopping ? "Stopping at a safe point…" : model.transferPaused ? "Paused · keep SSD connected" : model.stalled ? "No progress for 90 s · check the SSD" : "SSD transfer")
                        .foregroundColor(model.stalled ? Graphite.amber : Graphite.text)
                    Spacer()
                    Button(model.transferPaused ? "Continue" : "Pause") { model.controlTransfer(stop: false) }
                    Button("Stop") { model.controlTransfer(stop: true) }
                        .help("Stop safely. Copied blocks remain available for manual resume.")
                }.padding(.horizontal, 10).padding(.vertical, 4)
                .disabled(model.stopping || model.transferControl?.canInterrupt == false)
            }
            Group {
                if model.busy, let progress = model.progress {
                    SyncProgressView(value: progress)
                } else {
                    HStack(spacing: 7) {
                        if model.busy { ProgressView().controlSize(.small) }
                        else { Image(systemName: model.failed ? "exclamationmark.triangle.fill" : "info.circle").foregroundColor(Graphite.amber) }
                        Text(model.message).font(.system(size: 11)).fixedSize(horizontal: false, vertical: true)
                            .textSelection(.enabled).help(model.message)
                        if !model.busy, !model.problems.isEmpty {
                            Spacer()
                            Button("Show All (\(model.problems.count))…") { model.showProblems = true }
                        }
                    }
                    .padding(.horizontal, 10).padding(.vertical, 6)
                    .frame(maxWidth: .infinity, minHeight: 32, alignment: .leading)
                }
            }
            .background(Graphite.bar)
        }
        .buttonStyle(UtilityButton()).controlSize(.small).font(.system(size: 12))
        .foregroundColor(Graphite.text).accentColor(Graphite.amber)
        .background(Graphite.canvas).preferredColorScheme(.dark)
        .frame(minWidth: 510, idealWidth: 540, minHeight: 400, idealHeight: 434)
        .sheet(isPresented: $model.showRemoteSetup) { RemoteSetup(model: model) }
        .background(EmptyView().sheet(isPresented: $model.showPaths) { PathReportView(model: model) })
        .background(EmptyView().sheet(isPresented: $model.showProblems) { ProblemList(problems: model.problems) { model.showProblems = false } })
    }
}
