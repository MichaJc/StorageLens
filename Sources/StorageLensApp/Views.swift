import SwiftUI
import StorageCore

func color(_ safety: Safety) -> Color {
    switch safety {
    case .safe: .green
    case .caution: .orange
    case .never: .red
    case .unknown: .gray
    }
}

struct SafetyDot: View {
    let safety: Safety
    var body: some View {
        let label = switch safety {
        case .safe: "Safe to remove"
        case .caution: "Check first"
        case .never: "Protected"
        case .unknown: "Unknown"
        }
        Circle().fill(color(safety)).frame(width: 10, height: 10).help(label).accessibilityLabel(label)
    }
}

struct NodeRow: View {
    @EnvironmentObject var model: Model
    let node: Node
    var showPath = false
    var tint: Color?

    var body: some View {
        let verdict = model.rules.verdict(for: node.path)
        let blocked = model.rules.blockReason(for: node.path)
        HStack(spacing: 8) {
            Toggle("", isOn: Binding(get: { model.selected[node.id] != nil }, set: { _ in model.toggle(node) }))
                .labelsHidden()
                .disabled(blocked != nil)
                .help(blocked ?? "Select for cleaning")
            if let tint { RoundedRectangle(cornerRadius: 2).fill(tint).frame(width: 4, height: 18) }
            Image(systemName: node.isDirectory ? "folder.fill" : "doc.fill").foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 1) {
                Text(node.name).lineLimit(1).truncationMode(.middle)
                if showPath {
                    Text(Rulebook.logical(node.path)).font(.caption).foregroundStyle(.secondary)
                        .lineLimit(1).truncationMode(.middle)
                }
                if verdict.safety != .unknown {
                    Text("\(verdict.title) — \(verdict.advice)").font(.caption).foregroundStyle(.secondary).lineLimit(2)
                }
                if let a = model.advice[node.path]?.advice {
                    Text("Claude: \(label(a.safety)) — \(a.what)").font(.caption).foregroundStyle(color(a.safety)).lineLimit(2)
                }
            }
            Spacer()
            Text(formatBytes(node.size)).monospacedDigit()
            SafetyDot(safety: verdict.safety)
        }
        .contentShape(Rectangle())
        .help(Rulebook.logical(node.path))
        .contextMenu {
            Button("Ask Claude…") { model.askClaude(about: [node]) }
                .disabled(model.asking || verdict.safety == .never)
            Button("Reveal in Finder") { model.reveal(node.path) }
            if node.isDirectory {
                Button("Exclude from scans") { model.setIncluded(node.path, false) }
            }
            Button("Copy path") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(Rulebook.logical(node.path), forType: .string)
            }
        }
    }
}

struct FindingList: View {
    let findings: [Finding]
    let caption: String
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(caption).foregroundStyle(.secondary).padding(10)
            List(findings) { NodeRow(node: $0.node, showPath: true) }
        }
    }
}

struct CategoryView: View {
    @EnvironmentObject var model: Model
    let category: StorageCore.Category

    var body: some View {
        let items = model.analysis.items[category] ?? []
        let total = model.analysis.categories.first { $0.0 == category }?.1 ?? 0
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Button { model.category = nil } label: { Label("Overview", systemImage: "chevron.left") }
                Text(category.rawValue).font(.headline)
                Spacer()
                Text(formatBytes(total)).bold()
            }.padding(10)
            Text("Tick items, then use “Move to Holding” below. Greyed boxes are protected or outside your home folder. Items under 10 MB are not listed.")
                .font(.caption).foregroundStyle(.secondary).padding(.horizontal, 10).padding(.bottom, 6)
            List(items) { node in
                HStack {
                    NodeRow(node: node, showPath: true)
                    Button { model.reveal(node.path) } label: { Image(systemName: "magnifyingglass") }
                        .buttonStyle(.borderless).help("Reveal in Finder")
                }
            }
            .overlay { if items.isEmpty { Text("Only small items here.").foregroundStyle(.secondary) } }
        }
    }
}

struct OverviewView: View {
    @EnvironmentObject var model: Model

    var body: some View {
        if let category = model.category {
            CategoryView(category: category)
        } else {
            summary
        }
    }

    private var summary: some View {
        let v = model.volume
        let used = v.total - v.free
        return ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                VStack(alignment: .leading, spacing: 6) {
                    Text("\(formatBytes(used)) used of \(formatBytes(v.total))").font(.title2).bold()
                    ProgressView(value: Double(used), total: Double(max(v.total, 1)))
                    Text("\(formatBytes(v.free)) free now · about \(formatBytes(v.purgeable)) more that macOS can purge on its own")
                        .foregroundStyle(.secondary)
                }
                if let advice = v.restartAdvice {
                    HStack(alignment: .top, spacing: 10) {
                        Image(systemName: "restart.circle.fill").font(.title2).foregroundStyle(.blue)
                        VStack(alignment: .leading, spacing: 4) {
                            Text("Restart recommended").bold()
                            Text(advice).font(.callout)
                        }
                        Spacer()
                    }
                    .padding(12)
                    .background(Color.blue.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
                }
                if !model.held.isEmpty {
                    HStack {
                        Image(systemName: "tray.full.fill").foregroundStyle(.orange)
                        Text("\(formatBytes(model.held.reduce(0) { $0 + $1.size })) is waiting in Holding and still takes space. Oldest item: \(model.held.map { $0.date }.min()!.formatted(date: .abbreviated, time: .omitted)).")
                        Spacer()
                        Button("Open Holding") { model.pane = .holding }
                    }
                    .padding(12)
                    .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
                }
                HStack(alignment: .top, spacing: 16) {
                    card("Swap & sleep files", formatBytes(v.swap), "A restart shrinks these.")
                    card("Local Time Machine snapshots", "\(v.snapshots.count)",
                         v.snapshots.isEmpty ? "None found." : "macOS removes them when space runs low.")
                }
                if case .available(let titles)? = model.update {
                    HStack {
                        Image(systemName: "arrow.down.app.fill").foregroundStyle(.blue)
                        Text("A new version of StorageLens is available (\(titles.count) change\(titles.count == 1 ? "" : "s")).")
                        Spacer()
                        Button("How to update") { model.showUpdate() }
                    }
                    .padding(12).background(Color.blue.opacity(0.1), in: RoundedRectangle(cornerRadius: 8))
                }
                AttentionCard()
                MenuBarCard()
                if let result = model.result {
                    if model.scannedExclusions != model.excluded {
                        Text("Your folder choices changed. Rescan to apply them.").foregroundStyle(.orange)
                    }
                    Text("Where the space goes").font(.headline)
                    Text("Click a category to see what is in it.").font(.caption).foregroundStyle(.secondary)
                    let largest = max(model.analysis.categories.first?.1 ?? 1, 1)
                    ForEach(model.analysis.categories, id: \.0) { category, size in
                        Button { if category == .holding { model.pane = .holding } else { model.category = category } } label: {
                            HStack {
                                Text(category.rawValue).frame(width: 170, alignment: .leading)
                                GeometryReader { g in
                                    RoundedRectangle(cornerRadius: 4).fill(.tint)
                                        .frame(width: max(2, g.size.width * Double(size) / Double(largest)))
                                }.frame(height: 14)
                                Text(formatBytes(size)).monospacedDigit().frame(width: 90, alignment: .trailing)
                                Image(systemName: "chevron.right").foregroundStyle(.secondary)
                            }
                            .padding(.vertical, 2)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                    Text("“Other” is everything no rule describes. Browse it in the Explorer.")
                        .font(.caption).foregroundStyle(.secondary)
                    Text("Scanned \(formatBytes(result.root.size)) in \(result.fileCount.formatted()) files. APFS file clones are counted once per copy, so totals can be higher than real use.")
                        .font(.caption).foregroundStyle(.secondary)
                    if model.wholeDisk, used - result.root.size > 5_000_000_000 {
                        Text("\(formatBytes(used - result.root.size)) is not visible to the scan: excluded folders, the macOS system volume, snapshots, swap and folders it may not read.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    if !result.inaccessible.isEmpty { access(result) }
                } else {
                    Text("Press Scan to see what is using your space. Scanning only reads; it changes nothing.")
                }
            }
            .padding(20)
        }
    }

    private func card(_ title: String, _ value: String, _ note: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            Text(value).font(.title3).bold()
            Text(note).font(.caption).foregroundStyle(.secondary)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 8))
    }

    private func access(_ result: ScanResult) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("\(result.inaccessible.count) folders could not be read").bold()
            Text("Give StorageLens Full Disk Access to see more, then reopen it. Some system folders stay closed without admin rights.")
                .font(.callout)
            Button("Open Full Disk Access settings") {
                NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles")!)
            }
        }
        .padding(12)
        .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
    }
}

struct FoldersView: View {
    @EnvironmentObject var model: Model

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("Ticked folders are scanned. Unticked folders are skipped and never cleaned. Cloud-only files are never counted. Rescan after changing.")
                    .foregroundStyle(.secondary)
                Spacer()
                Button("Exclude another folder…") { model.chooseFolder() }
            }.padding(10)
            List(model.folderChoices, id: \.self) { path in
                Toggle(isOn: Binding(get: { !model.excluded.contains(path) }, set: { model.setIncluded(path, $0) })) {
                    Text(label(path))
                }
            }
        }
    }

    private func label(_ path: String) -> String {
        let short = (path as NSString).abbreviatingWithTildeInPath
        switch short {
        case "~/Library/Mobile Documents": return "iCloud Drive  (\(short))"
        case "~/Library/CloudStorage": return "Google Drive, Dropbox, OneDrive  (\(short))"
        default: return short
        }
    }
}

struct HoldingView: View {
    @EnvironmentObject var model: Model

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("Moved items stay here until you delete them. Nothing is removed automatically.")
                    .foregroundStyle(.secondary)
                Spacer()
                Button("Delete all permanently…") { model.confirmPurge = model.held }.disabled(model.held.isEmpty)
            }.padding(10)
            List(model.held) { item in
                HStack {
                    VStack(alignment: .leading) {
                        Text(item.originalPath).lineLimit(1).truncationMode(.middle).help(item.originalPath)
                        Text(item.date.formatted()).font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Text(formatBytes(item.size)).monospacedDigit()
                    Button("Restore") { model.restore(item) }
                    Button("Delete…") { model.confirmPurge = [item] }
                }
            }
        }
        .confirmationDialog(
            "Permanently delete \(model.confirmPurge.count) item(s), \(formatBytes(model.confirmPurge.reduce(0) { $0 + $1.size }))?",
            isPresented: Binding(get: { !model.confirmPurge.isEmpty }, set: { if !$0 { model.confirmPurge = [] } })
        ) {
            let items = model.confirmPurge
            Button("Delete permanently", role: .destructive) { model.purge(items, source: "Delete permanently, Holding") }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This cannot be undone.")
        }
    }
}
