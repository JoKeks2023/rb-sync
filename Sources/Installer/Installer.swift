import SwiftUI
import AppKit
import RBSyncCore

@main
struct SetupApp: App {
    var body: some Scene {
        WindowGroup("RB Sync Installer") {
            SetupView()
        }.windowStyle(.hiddenTitleBar).commands { CommandGroup(replacing: .newItem) {} }
    }
}

private struct SetupView: View {
    private let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
    @State private var selected = Set(Installation.products.prefix(2).map { $0.identifier })
    @State private var working = false
    @State private var installed = false
    @State private var message = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 56, height: 56)
                VStack(alignment: .leading, spacing: 3) {
                    Text("RB Sync").font(.title.bold())
                    Text("macOS   /   " + version).font(.system(.caption, design: .monospaced)).foregroundStyle(.secondary)
                }
                Spacer()
                if working { ProgressView().controlSize(.small) }
            }
            Divider()
            if installed {
                Label("Installation abgeschlossen", systemImage: "checkmark.circle.fill").font(.headline)
                Text("Starte deine DJ-App über den passenden RB-Sync-Launcher. Beim ersten Start wählst du die Original-App aus.")
                Text("RB = rekordbox    ·    T3 = Traktor Pro 3    ·    T4 = Traktor Pro 4").font(.caption)
            } else {
                Text("RB Sync und alle drei Launcher werden zusammen in ~/Applications/RB Sync installiert.")
                Text("Zum Dock hinzufügen").font(.headline)
                ForEach(Installation.products, id: \.identifier) { app in
                    Toggle(isOn: Binding(get: { selected.contains(app.identifier) }, set: { enabled in
                        if enabled { selected.insert(app.identifier) } else { selected.remove(app.identifier) }
                    })) {
                        Text(app.title)
                        Spacer()
                        Text(String(app.name.dropLast(4))).foregroundStyle(.secondary).font(.caption.monospaced())
                    }
                }
                Text(selected.isEmpty ? "Das Dock bleibt unverändert." : "Das Dock wird kurz neu gestartet. Bereits vorhandene RB-Sync-Symbole der Auswahl werden aktualisiert.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if !message.isEmpty { Text(message).foregroundColor(.orange).textSelection(.enabled) }
            Divider()
            HStack {
                Button(installed ? "Fertig" : "Abbrechen") { NSApp.terminate(nil) }.keyboardShortcut(.cancelAction)
                Spacer()
                if installed {
                    Button("Im Finder zeigen") { NSWorkspace.shared.open(Installation.destination) }
                    Button("RB Sync öffnen") {
                        NSWorkspace.shared.openApplication(at: Installation.destination.child("RB Sync.app"), configuration: .init()) { _, error in
                            DispatchQueue.main.async {
                                if let error = error { message = error.localizedDescription }
                                else { NSApp.terminate(nil) }
                            }
                        }
                    }.keyboardShortcut(.defaultAction)
                } else {
                    Button("Installieren", action: install).keyboardShortcut(.defaultAction)
                }
            }
        }.padding(24).frame(width: 470).fixedSize(horizontal: false, vertical: true)
            .disabled(working).tint(.orange).preferredColorScheme(.dark)
    }

    private func install() {
        working = true
        message = ""
        let payload = Bundle.main.bundleURL.child("Contents/Helpers")
        let choices = selected
        DispatchQueue.global(qos: .userInitiated).async {
            let result = Result { try Installation.install(payload: payload, version: version) }
            DispatchQueue.main.async {
                working = false
                do {
                    try result.get()
                    installed = true
                    try Installation.pin(choices)
                } catch { message = (error as? Failure)?.message ?? error.localizedDescription }
            }
        }
    }
}
