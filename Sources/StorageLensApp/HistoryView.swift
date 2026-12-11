import SwiftUI
import StorageCore

struct HistoryView: View {
    @EnvironmentObject var model: Model
    @EnvironmentObject var tools: Tools

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Every move, restore, deletion (including models and snapshots), removed iCloud download and quit request made by StorageLens, newest first. Actions from before this view existed are not listed.")
                    .foregroundStyle(.secondary)
                Spacer()
                Button("Refresh") { tools.loadHistory() }
                Button("Show log file") { model.reveal(model.cleaner.history.url.path) }
                    .disabled(tools.history.isEmpty)
            }
            List(tools.history) { entry in
                HStack(alignment: .top) {
                    Image(systemName: entry.failure != nil ? "xmark.circle" : icon(entry.action))
                        .foregroundStyle(entry.failure != nil ? Color.secondary : entry.action == .deleted ? .red : .accentColor)
                    VStack(alignment: .leading) {
                        Text((entry.failure == nil ? "" : "Not done: ") + entry.action.rawValue).bold()
                        Text((entry.path as NSString).abbreviatingWithTildeInPath)
                            .lineLimit(1).truncationMode(.middle).textSelection(.enabled).help(entry.path)
                        Text("From: \(entry.source)").font(.caption).foregroundStyle(.secondary).help(entry.program)
                        if let failure = entry.failure { Text(failure).font(.caption).foregroundStyle(.orange) }
                    }
                    Spacer()
                    VStack(alignment: .trailing) {
                        Text(entry.date.formatted(date: .abbreviated, time: .standard))
                        if entry.size > 0 { Text(formatBytes(entry.size)).foregroundStyle(.secondary) }
                    }.font(.callout).monospacedDigit()
                }
            }
            .overlay { if tools.history.isEmpty { Text("Nothing recorded yet.").foregroundStyle(.secondary) } }
        }
        .padding(12)
        .onAppear { tools.loadHistory() }
    }

    private func icon(_ action: HistoryEntry.Action) -> String {
        switch action {
        case .moved: "tray.and.arrow.down"
        case .restored: "arrow.uturn.backward"
        case .deleted: "trash.fill"
        case .quit: "power"
        case .offloaded: "icloud"
        }
    }
}

extension Tools {
    func loadHistory() { history = model.cleaner.history.entries() }
}
