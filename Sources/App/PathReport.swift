import RBSyncCore
import SwiftUI

// Details stay on this Mac. Nothing in this view is written to the log,
// the repository or a device receipt.
struct PathReportView: View {
    @ObservedObject var model: Desktop
    @State private var open = Set<String>()

    private func symbol(_ verdict: TrackReport.Verdict) -> (String, Color) {
        switch verdict {
        case .verified: return ("checkmark.circle.fill", .green)
        case .partial: return ("circle.lefthalf.filled", Graphite.amber)
        case .problems: return ("exclamationmark.triangle.fill", .red)
        case .unverified: return ("questionmark.circle", Graphite.amber)
        }
    }

    private func headline(_ verdict: TrackReport.Verdict) -> String {
        switch verdict {
        case .verified: return "All tracks found"
        case .partial: return "Partly checked"
        case .problems: return "Needs attention"
        case .unverified: return "Not verified"
        }
    }

    private func rows(_ report: TrackReport, _ state: TrackState) -> some View {
        let id = report.app + state.rawValue
        let examples = report.examples[state] ?? []
        return VStack(alignment: .leading, spacing: 4) {
            Button {
                if open.remove(id) == nil { open.insert(id) }
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: open.contains(id) ? "chevron.down" : "chevron.right").frame(width: 10)
                        .opacity(examples.isEmpty ? 0 : 1)
                    Text(state.title)
                    Spacer()
                    Text(String(report.counts[state] ?? 0)).monospacedDigit()
                }.contentShape(Rectangle())
            }.buttonStyle(.plain).disabled(examples.isEmpty)
            if open.contains(id) {
                Text(state.advice).foregroundColor(Graphite.muted).fixedSize(horizontal: false, vertical: true)
                ForEach(examples, id: \.self) { example in
                    VStack(alignment: .leading, spacing: 1) {
                        Text(example.path.isEmpty ? "Empty location" : example.path).textSelection(.enabled)
                        if let other = example.candidate, other != example.path {
                            Text("Same relative path: " + other).foregroundColor(Graphite.amber).textSelection(.enabled)
                        }
                    }.font(.system(size: 11, design: .monospaced)).fixedSize(horizontal: false, vertical: true)
                }
                if let count = report.counts[state], count > examples.count {
                    Text("and \(count - examples.count) more").foregroundColor(Graphite.muted)
                }
            }
        }
    }

    private func section(_ report: TrackReport) -> some View {
        let (icon, color) = symbol(report.verdict)
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 7) {
                Image(systemName: icon).foregroundColor(color)
                Text(report.app).fontWeight(.semibold)
                Spacer()
                Text(headline(report.verdict)).foregroundColor(Graphite.muted)
            }
            ForEach(report.sources, id: \.self) { Text($0).foregroundColor(Graphite.muted) }
            ForEach(report.notes, id: \.self) { Text($0).foregroundColor(Graphite.amber).fixedSize(horizontal: false, vertical: true) }
            ForEach(TrackState.allCases.filter { report.counts[$0, default: 0] > 0 }, id: \.self) { rows(report, $0) }
            if report.outside > 0 {
                Text("\(report.outside) found tracks are outside the synced folders and will not reach the other Mac.")
                    .foregroundColor(Graphite.amber).fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(9).frame(maxWidth: .infinity, alignment: .leading)
        .background(Graphite.panel).border(Graphite.line)
    }

    private var exportRow: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                Text("rekordbox XML").fontWeight(.medium)
                Text(model.exportFile.map { ($0.path as NSString).abbreviatingWithTildeInPath } ?? "None selected")
                    .lineLimit(1).truncationMode(.middle).foregroundColor(Graphite.muted)
                Spacer()
                if !model.exportPath.isEmpty { Button("Clear") { model.setExport(nil) } }
                Button("Choose…") { model.chooseExport() }
            }
            Text("In rekordbox choose File → Export Collection in xml format. Saved as rekordbox.xml at the top of a synced media folder, it is found automatically on both Macs. Export again after changes.")
                .foregroundColor(Graphite.muted).fixedSize(horizontal: false, vertical: true)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Music paths").font(.headline)
            Text("Checks whether the files your DJ libraries point to exist on this Mac. Read-only.")
                .foregroundColor(Graphite.muted)
            exportRow
            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    if model.pathReports.isEmpty && !model.busy { Text("No check yet").foregroundColor(Graphite.muted) }
                    ForEach(model.pathReports, id: \.app) { section($0) }
                }
            }.frame(minHeight: 120, maxHeight: 330)
            HStack {
                if model.busy { ProgressView().controlSize(.small); Text("Checking…") }
                Spacer()
                Button("Check Again") { model.checkPaths() }
                Button("Done") { model.showPaths = false }.keyboardShortcut(.defaultAction)
            }
        }
        .disabled(model.busy)
        .font(.system(size: 12)).buttonStyle(UtilityButton()).controlSize(.small)
        .foregroundColor(Graphite.text).padding(16).frame(width: 490)
        .background(Graphite.canvas).preferredColorScheme(.dark)
    }
}

// Every item that stopped the last transfer. Shown on this Mac only.
struct ProblemList: View {
    let problems: [FileProblem]
    let close: () -> Void

    private var groups: [(reason: String, items: [FileProblem])] {
        Dictionary(grouping: problems, by: \.reason)
            .map { (reason: $0.key, items: $0.value.sorted { $0.url.path < $1.url.path }) }
            .sorted { $0.items.count == $1.items.count ? $0.reason < $1.reason : $0.items.count > $1.items.count }
    }

    private func folder(_ problem: FileProblem) -> String {
        (problem.url.deletingLastPathComponent().path as NSString).abbreviatingWithTildeInPath
    }

    private func copyList() {
        let text = groups.map { group in
            ([group.reason] + group.items.map { folder($0) + "/" + $0.name }).joined(separator: "\n")
        }.joined(separator: "\n\n")
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Items that cannot be synced").font(.headline)
            Text("\(problems.count) found. No files were transferred. Fix these and run the same action again.")
                .foregroundColor(Graphite.muted)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 8) {
                    ForEach(groups, id: \.reason) { group in
                        Section(header: Text("\(group.items.count) · " + group.reason)
                            .fontWeight(.medium).foregroundColor(Graphite.amber).fixedSize(horizontal: false, vertical: true)) {
                            ForEach(group.items, id: \.url) { item in
                                HStack(alignment: .top) {
                                    VStack(alignment: .leading, spacing: 1) {
                                        Text(item.name).textSelection(.enabled)
                                        Text(folder(item)).foregroundColor(Graphite.muted).textSelection(.enabled)
                                    }.font(.system(size: 11, design: .monospaced)).fixedSize(horizontal: false, vertical: true)
                                    Spacer()
                                    Button { NSWorkspace.shared.activateFileViewerSelecting([item.url]) }
                                        label: { Image(systemName: "magnifyingglass") }
                                        .buttonStyle(.plain).help("Show in Finder").accessibilityLabel("Show \(item.name) in Finder")
                                }
                            }
                        }
                    }
                }.frame(maxWidth: .infinity, alignment: .leading).padding(9)
            }
            .frame(minHeight: 120, maxHeight: 330).background(Graphite.panel).border(Graphite.line)
            HStack {
                Button("Copy List") { copyList() }
                Spacer()
                Button("Done") { close() }.keyboardShortcut(.defaultAction)
            }
        }
        .font(.system(size: 12)).buttonStyle(UtilityButton()).controlSize(.small)
        .foregroundColor(Graphite.text).padding(16).frame(width: 490)
        .background(Graphite.canvas).preferredColorScheme(.dark)
    }
}
