import SwiftUI
import AppKit
import CoreServices
import StorageCore

/// One screen for every read-only report.
struct ReportView: View {
    @EnvironmentObject var model: Model
    @EnvironmentObject var tools: Tools
    let pane: Pane

    private var note: String {
        switch pane {
        case .space: "Explains the space a file scan cannot show, including what macOS calls System Data. Read only."
        case .hogs: "Large things in places people rarely look, with how to deal with each one. Read only: nothing is removed from here."
        case .health: "A quick check of battery, disk, backup and protection. Read only."
        case .privacy: "Which apps hold sensitive permissions. Change them in System Settings; StorageLens only reads."
        case .browsers: "What your browser extensions can see, and network settings that adware changes. Read only."
        case .backup: "Large things your Time Machine backup includes although they could be downloaded or rebuilt. Read only; nothing is excluded for you."
        case .spotlight: "The state of Spotlight search. Read only: nothing is reindexed or restarted."
        case .slow: "The usual reasons a Mac feels slow, as they are right now. Press Check again while it is slow. Read only."
        case .network: "Finds where a slow connection is. Pressing the button sends a few pings to your router and apple.com. Nothing is changed."
        case .crashes: "A summary of the reports macOS wrote in the last 30 days. Read only."
        default: "What keeps your Mac awake and which of your programs use the network. System services run by macOS are not visible without admin rights."
        }
    }

    var body: some View {
        ToolPage(note: note) {
            VStack(alignment: .leading) {
                HStack {
                    Button(tools.reports[pane] == nil ? "Check now" : "Check again") { run() }
                    Spacer()
                    if let sections = tools.reports[pane] {
                        Button("Copy report") {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(text(sections), forType: .string)
                        }
                    }
                }
                List {
                    ForEach(tools.reports[pane] ?? []) { section in
                        Section(section.title) { ForEach(section.rows) { InsightRow(row: $0) } }
                    }
                }
            }
        }
        .id(pane)
        .onAppear { if tools.reports[pane] == nil && tools.busy == nil && pane != .hogs && pane != .network { run() } }
    }

    private func text(_ sections: [InsightSection]) -> String {
        sections.map { section in
            "## \(section.title)\n" + section.rows.map { "- \($0.title): \($0.value)" }.joined(separator: "\n")
        }.joined(separator: "\n\n")
    }

    private func run() {
        let pane = pane
        // Values the report needs from the app are taken before leaving the main thread.
        let scanned = model.wholeDisk ? model.result?.root.size : nil
        let unreadable = model.result?.inaccessible.count ?? 0
        let job: @Sendable () -> [InsightSection]
        switch pane {
        case .space:
            job = {
                let v = VolumeInfo.current()
                return SpaceReport.sections(apfs: Probe.read("/usr/sbin/diskutil", ["apfs", "list", "-plist"]),
                                            scanned: scanned, unreadable: unreadable, purgeable: v.purgeable, snapshots: v.snapshots.count)
            }
        case .hogs: job = { Hogs.find(cancelled: { Task.isCancelled }) }
        case .health: job = { Health.check() }
        case .privacy: job = { Privacy.check(name: appName) }
        case .crashes: job = { Crashes.check() }
        case .backup: job = { BackupBloat.check(cancelled: { Task.isCancelled }) }
        case .spotlight: job = { SpotlightStatus.check() }
        case .slow: job = { SlowCheck.check() }
        case .network: job = { NetworkCheck.check() }
        case .browsers: job = { Browsers.check() }
        default: job = { Awake.check() }
        }
        tools.work("Checking…", job) { tools.reports[pane] = $0 }
    }
}

/// The installed app for a bundle ID or path, or nil.
private func appName(_ client: String) -> String? {
    if client.hasPrefix("/") {
        return FileManager.default.fileExists(atPath: client) ? (client as NSString).lastPathComponent : nil
    }
    let urls = LSCopyApplicationURLsForBundleIdentifier(client as CFString, nil)?.takeRetainedValue() as? [URL]
    return urls?.first.map { $0.deletingPathExtension().lastPathComponent }
}

private struct InsightRow: View {
    @EnvironmentObject var model: Model
    let row: Insight

    var body: some View {
        HStack(alignment: .top) {
            Image(systemName: icon).foregroundStyle(color).frame(width: 18)
            VStack(alignment: .leading) {
                Text(row.title).textSelection(.enabled)
                if !row.note.isEmpty { Text(row.note).font(.caption).foregroundStyle(.secondary).textSelection(.enabled) }
            }
            Spacer()
            Text(row.value).monospacedDigit()
            if let path = row.path { RevealButton(path: path) }
            if let settings = row.settings, let url = URL(string: settings) {
                Button { NSWorkspace.shared.open(url) } label: { Image(systemName: "gearshape") }
                    .buttonStyle(.borderless).help("Open in System Settings")
            }
        }
    }

    private var icon: String {
        switch row.status {
        case .good: "checkmark.circle.fill"
        case .warning: "exclamationmark.triangle.fill"
        case .info: "info.circle"
        case .unknown: "questionmark.circle"
        }
    }

    private var color: Color {
        switch row.status {
        case .good: .green
        case .warning: .orange
        case .info, .unknown: .secondary
        }
    }
}
