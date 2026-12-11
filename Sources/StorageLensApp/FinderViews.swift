import AppKit
import SwiftUI
import ImageIO
import StorageCore

struct SearchView: View {
    @EnvironmentObject var tools: Tools

    var body: some View {
        VStack(spacing: 0) {
            Picker("Where", selection: $tools.searchScan) {
                Text("Files and apps now").tag(false)
                Text("Large items in last scan").tag(true)
            }.pickerStyle(.segmented).labelsHidden().fixedSize().padding(.top, 8)
            if tools.searchScan { ScanSearchView() } else { LiveSearchView() }
        }
    }
}

struct LiveSearchView: View {
    @EnvironmentObject var model: Model
    @EnvironmentObject var tools: Tools

    var body: some View {
        ToolPage(note: "Finds apps and files by name with the search index of your Mac, even when the Spotlight window does not open. Press Return to search. Library, hidden and excluded folders are left out.") {
            VStack(alignment: .leading) {
                TextField("Name of an app or file…", text: $tools.liveText).textFieldStyle(.roundedBorder).onSubmit { search() }
                if let hits = tools.liveHits {
                    Text(hits.count == 100 ? "Showing the first 100 matches." : "\(hits.count) match(es).").font(.caption)
                    List(hits) { hit in
                        HStack {
                            Image(nsImage: NSWorkspace.shared.icon(forFile: hit.path)).resizable().frame(width: 20, height: 20)
                            VStack(alignment: .leading) {
                                Text(hit.name).lineLimit(1)
                                Text((hit.path as NSString).abbreviatingWithTildeInPath).font(.caption)
                                    .foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                            }
                            Spacer()
                            if FindNow.mayOpen(hit.path) {
                                Button("Open") { NSWorkspace.shared.open(URL(fileURLWithPath: hit.path)) }
                            }
                            RevealButton(path: hit.path)
                        }
                    }
                } else {
                    Spacer()
                }
            }
        }
    }

    private func search() {
        let text = tools.liveText, excluded = Exclusions(model.excluded)
        tools.work("Searching…", { FindNow.search(text, excluded: excluded) }) { hits in
            tools.liveHits = hits ?? []
            if hits == nil { model.message = Message(title: "Search failed", text: "macOS did not answer the search. The index may be off.") }
        }
    }
}

struct ScanSearchView: View {
    @EnvironmentObject var model: Model
    @EnvironmentObject var tools: Tools

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Searches the last scan: folders over 1 MB and files over 10 MB. Tick results to move them to Holding.")
                .foregroundStyle(.secondary)
            if let root = model.result?.root {
                HStack {
                    TextField("Name contains…", text: $tools.searchText).textFieldStyle(.roundedBorder)
                    Picker("Kind", selection: $tools.searchKind) {
                        ForEach(NodeSearch.Kind.allCases) { Text($0.rawValue).tag($0) }
                    }.fixedSize()
                    Picker("At least", selection: $tools.searchMinimum) {
                        Text("Any size").tag(Int64(0))
                        Text("100 MB").tag(Int64(100_000_000))
                        Text("1 GB").tag(Int64(1_000_000_000))
                        Text("10 GB").tag(Int64(10_000_000_000))
                    }.fixedSize()
                }
                let results = NodeSearch.find(root, text: tools.searchText, kind: tools.searchKind, minimum: tools.searchMinimum)
                Text(results.count == 300 ? "Showing the 300 largest matches." : "\(results.count) match(es).").font(.caption)
                List(results) { NodeRow(node: $0, showPath: true) }
            } else {
                Text("Press Scan first.")
                Spacer()
            }
        }.padding(12)
    }
}

struct AppInsightsView: View {
    @EnvironmentObject var model: Model
    @EnvironmentObject var tools: Tools

    var body: some View {
        ToolPage(note: "Your apps by size, including their data, and by when you last opened them, as far as Spotlight knows. Intel-only apps need Rosetta, which Apple is ending after macOS 27: look for an Apple silicon version.") {
            VStack(alignment: .leading) {
                HStack {
                    Button(tools.appUsage == nil ? "Check apps" : "Check again") { load() }
                    Picker("Sort by", selection: $tools.appSort) {
                        Text("Size").tag("Size")
                        Text("Longest unused").tag("Unused")
                        Text("Intel-only first").tag("Intel")
                    }.fixedSize()
                    Spacer()
                    if let list = tools.appUsage {
                        Text("\(list.filter { $0.intelOnly }.count) Intel-only")
                    }
                }
                List(sorted) { item in
                    HStack {
                        VStack(alignment: .leading) {
                            Text(item.app.name)
                            Text(item.lastUsed.map { "Last opened \($0.formatted(date: .abbreviated, time: .omitted))" } ?? "No opening recorded")
                                .font(.caption).foregroundStyle(.secondary)
                            if !item.copies.isEmpty {
                                Text("Also at: " + item.copies.map { ($0 as NSString).abbreviatingWithTildeInPath }.joined(separator: ", "))
                                    .font(.caption).foregroundStyle(.orange).lineLimit(1).truncationMode(.middle)
                            }
                        }
                        if item.intelOnly { Text("Intel only").font(.caption).bold().foregroundStyle(.orange) }
                        Spacer()
                        VStack(alignment: .trailing) {
                            Text(formatBytes(item.total)).monospacedDigit()
                            if item.dataSize > 0 {
                                Text("app \(formatBytes(item.size)) + data \(formatBytes(item.dataSize))")
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        RevealButton(path: item.app.path)
                        Button("Uninstall…") {
                            model.pane = .uninstall
                            tools.ticked = []
                            tools.choose(item.app)
                        }
                    }
                }
            }
        }
    }

    private var sorted: [AppUsage] {
        let list = tools.appUsage ?? []
        switch tools.appSort {
        case "Unused": return list.sorted { ($0.lastUsed ?? .distantPast) < ($1.lastUsed ?? .distantPast) }
        case "Intel": return list.sorted { ($0.intelOnly ? 0 : 1) < ($1.intelOnly ? 0 : 1) }
        default: return list
        }
    }

    private func load() {
        let uninstaller = Uninstaller(rules: model.rules)
        tools.work("Reading your apps…", { AppInsights.read(uninstaller.apps(), uninstaller: uninstaller, cancelled: { Task.isCancelled }) }) {
            tools.appUsage = $0
        }
    }
}

struct CapturesView: View {
    @EnvironmentObject var model: Model
    @EnvironmentObject var tools: Tools

    var body: some View {
        ToolPage(note: "Screenshots and screen recordings in your personal folders, recognised by their default names. Oldest first.") {
            VStack(alignment: .leading) {
                HStack {
                    Button("Search") {
                        let excluded = Exclusions(model.excluded)
                        tools.extraTicks = []
                        tools.work("Looking for screenshots…", {
                            ScreenCaptures.find(excluded: excluded, cancelled: { Task.isCancelled })
                        }) { tools.captures = $0 }
                    }
                    if let list = tools.captures {
                        Text("\(list.count) found, \(formatBytes(list.reduce(0) { $0 + $1.size }))")
                        Button("Tick all") { tools.extraTicks = Set(list.map { $0.path }) }
                        Button("Untick all") { tools.extraTicks = [] }
                    }
                    Spacer()
                    MoveTicked(items: (tools.captures ?? []).map { ($0.path, $0.size) }) { done in
                        tools.captures?.removeAll { done.contains($0.path) }
                    }
                }
                List(tools.captures ?? []) { f in
                    ItemRow(path: f.path, title: (f.path as NSString).abbreviatingWithTildeInPath,
                            note: "Changed \(f.date.formatted(date: .abbreviated, time: .omitted))", size: f.size)
                }
            }
        }
    }
}

struct SimilarView: View {
    @EnvironmentObject var model: Model
    @EnvironmentObject var tools: Tools

    private var removable: [FileEntry] {
        // Checked again: a kept picture must still exist and nothing may have changed.
        (tools.similar ?? []).flatMap { $0.removable(tools.extraTicks) }
    }

    var body: some View {
        let chosen = removable
        let total = formatBytes(chosen.reduce(0) { $0 + $1.size })
        ToolPage(note: "Resized, re-saved and nearly identical pictures (crops and burst shots can be missed), in your personal folders (not inside the Photos library). Compare them yourself: similar is not identical. One of each group always stays. Looks at up to 3000 of the largest pictures, on this Mac only.") {
            VStack(alignment: .leading) {
                HStack {
                    Button("Search") { search() }
                    Spacer()
                    Button("Move \(chosen.count) to Holding (\(total))…") { tools.confirmExtra = true }
                        .disabled(chosen.isEmpty)
                        .confirmationDialog("Move \(chosen.count) picture(s) to Holding?", isPresented: $tools.confirmExtra) {
                            Button("Move to Holding") { move(removable) }
                            Button("Cancel", role: .cancel) {}
                        } message: {
                            Text("Nothing is deleted. You can restore them from Holding.\n\n"
                                 + chosen.map { ($0.path as NSString).abbreviatingWithTildeInPath }.joined(separator: "\n"))
                        }
                }
                if tools.similar?.isEmpty == true { Text("No similar pictures found.") }
                List {
                    ForEach(tools.similar ?? []) { group in
                        Section("\(group.files.count) similar pictures") {
                            ForEach(group.files) { file in row(file, group) }
                        }
                    }
                }
            }
        }
    }

    private func row(_ file: FileEntry, _ group: DuplicateGroup) -> some View {
        HStack {
            Tick(on: tools.extraTicks.contains(file.path)) {
                if tools.extraTicks.remove(file.path) != nil { return }
                if group.mayRemove(tools.extraTicks.union([file.path])) { tools.extraTicks.insert(file.path) }
                else { model.message = Message(title: "One stays", text: "At least one picture of each group is kept.") }
            }
            Thumbnail(path: file.path)
            VStack(alignment: .leading) {
                Text((file.path as NSString).abbreviatingWithTildeInPath).lineLimit(1).truncationMode(.middle)
                Text("Changed \(file.date.formatted(date: .abbreviated, time: .shortened))").font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Text(formatBytes(file.size)).monospacedDigit()
            RevealButton(path: file.path)
        }
    }

    private func search() {
        let excluded = Exclusions(model.excluded), roots = FileSearch.defaultRoots()
        tools.extraTicks = []
        tools.work("Comparing pictures. This can take a few minutes…", {
            SimilarImages.find(roots, excluded: excluded, cancelled: { Task.isCancelled })
        }) { tools.similar = $0 }
    }

    private func move(_ files: [FileEntry]) {
        tools.hold(files.map { ($0.path, $0.size) }) { done, failed in
            let moved = Set(done.map { $0.originalPath })
            tools.similar = tools.similar?.compactMap { group in
                let rest = group.files.filter { !moved.contains($0.path) }
                return rest.count > 1 ? DuplicateGroup(files: rest, reclaimable: rest.dropFirst().reduce(0) { $0 + $1.size }) : nil
            }
            tools.extraTicks = []
            tools.report(done, failed)
        }
    }
}

private struct Thumbnail: View {
    let path: String
    final class Holder: ObservableObject { @Published var image: NSImage? }
    @StateObject private var holder = Holder()

    var body: some View {
        Group {
            if let image = holder.image { Image(nsImage: image).resizable().scaledToFit() } else { Color.gray.opacity(0.2) }
        }
        .frame(width: 64, height: 48)
        .task(id: path) {
            let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                            kCGImageSourceThumbnailMaxPixelSize: 160,
                                            kCGImageSourceCreateThumbnailWithTransform: true]
            guard let source = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, nil),
                  let small = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return }
            holder.image = NSImage(cgImage: small, size: .zero)
        }
    }
}

struct SavingsView: View {
    @EnvironmentObject var model: Model
    @EnvironmentObject var tools: Tools

    var body: some View {
        ToolPage(note: "What the tools here could free, easiest first. This page only looks; each button opens the tool where you decide. iCloud downloads and duplicate searches are not included; the Trash only when it can be read.") {
            VStack(alignment: .leading) {
                HStack {
                    Button(tools.savings == nil ? "Look for savings" : "Look again") { search() }
                    Spacer()
                    Text("\(formatBytes(model.volume.free)) free now").foregroundStyle(.secondary)
                }
                if let list = tools.savings {
                    let easy = list.filter { $0.ease == .easy }.reduce(0) { $0 + $1.bytes }
                    Text("\(formatBytes(easy)) is easy to free. The rest needs your judgement; the amounts are an upper limit, not a recommendation.")
                        .font(.headline)
                    List(list) { source in
                        HStack {
                            Image(systemName: source.ease == .easy ? "checkmark.circle.fill" : source.ease == .check ? "eye.circle" : "exclamationmark.triangle")
                                .foregroundStyle(source.ease == .easy ? .green : source.ease == .check ? Color.accentColor : .orange)
                            VStack(alignment: .leading) {
                                Text(source.title)
                                Text("\(source.count) item(s). \(source.note)").font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Text(formatBytes(source.bytes)).monospacedDigit()
                            Button("Open") {
                                if source.tool == .trash { NSWorkspace.shared.open(URL(fileURLWithPath: NSHomeDirectory() + "/.Trash")) }
                                else { model.pane = pane(source.tool) }
                            }
                        }
                    }
                    if list.isEmpty { Text("Nothing found.") }
                }
            }
        }
    }

    private func pane(_ tool: Savings.Source.Tool) -> Pane {
        switch tool {
        case .holding: .holding
        case .trash: .savings
        case .safeClean: .clean
        case .installers: .installers
        case .captures: .captures
        case .projects: .projects
        case .models: .models
        case .hidden: .hogs
        }
    }

    private func search() {
        let held = model.held, rules = model.rules, excluded = Exclusions(model.excluded), running = tools.running
        tools.work("Looking through everything. This takes a little while…", {
            Savings.find(held: held, rules: rules, running: running.union(SafeClean.processNames()), excluded: excluded,
                         cancelled: { Task.isCancelled })
        }) { tools.savings = $0 }
    }
}
