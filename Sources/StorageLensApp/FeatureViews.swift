import SwiftUI
import AppKit
import Charts
import StorageCore

private func short(_ path: String) -> String { (path as NSString).abbreviatingWithTildeInPath }
private func day(_ date: Date) -> String { date.formatted(date: .abbreviated, time: .omitted) }

private func copy(_ text: String) {
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(text, forType: .string)
}

/// A row with an optional tick box.
struct ItemRow: View {
    @EnvironmentObject var tools: Tools
    let path: String
    let title: String
    let note: String
    let size: Int64
    var tickable = true

    var body: some View {
        HStack {
            if tickable {
                Tick(on: tools.extraTicks.contains(path)) {
                    if tools.extraTicks.remove(path) == nil { tools.extraTicks.insert(path) }
                }
            }
            VStack(alignment: .leading) {
                Text(title).lineLimit(1).truncationMode(.middle).help(path)
                Text(note).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Text(formatBytes(size)).monospacedDigit()
            RevealButton(path: path)
        }
    }
}

/// "Move to Holding…" for ticked rows, with a confirmation listing them.
struct MoveTicked: View {
    @EnvironmentObject var tools: Tools
    let items: [(path: String, size: Int64)]
    var warning = "Nothing is deleted. You can restore them from Holding."
    let moved: (Set<String>) -> Void

    var body: some View {
        let chosen = items.filter { tools.extraTicks.contains($0.path) }
        let total = formatBytes(chosen.reduce(0) { $0 + $1.size })
        Button("Move \(chosen.count) to Holding (\(total))…") { tools.confirmExtra = true }
            .disabled(chosen.isEmpty)
            .confirmationDialog("Move \(chosen.count) item(s), \(total), to Holding?", isPresented: $tools.confirmExtra) {
                Button("Move to Holding") {
                    tools.hold(chosen) { done, failed in
                        moved(Set(done.map { $0.originalPath }))
                        tools.extraTicks = []
                        tools.report(done, failed)
                    }
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text(warning + "\n\n" + chosen.map { short($0.path) }.joined(separator: "\n"))
            }
    }
}

struct GrewView: View {
    @EnvironmentObject var model: Model
    @EnvironmentObject var tools: Tools

    private var latest: ScanStore.Summary? { tools.summaries.last }
    private var earlier: [ScanStore.Summary] {
        guard let latest else { return [] }
        return tools.summaries.dropLast().filter { $0.comparable(with: latest) }.reversed()
    }
    private var base: ScanStore.Summary? { earlier.first { $0.date == tools.compareWith } ?? earlier.first }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Compares your latest scan with an earlier one of the same kind. Changes of 100 MB or more are listed.")
                .foregroundStyle(.secondary)
            if let latest, let base {
                HStack {
                    Picker("Compare with", selection: Binding(get: { base.date }, set: { tools.compareWith = $0 })) {
                        ForEach(earlier) { Text($0.date.formatted(date: .abbreviated, time: .shortened)).tag($0.date) }
                    }.fixedSize()
                    Spacer()
                    Text("Total: \(signed(latest.total - base.total)) since then").bold()
                }
                trend(latest)
                let changes = ScanStore.changes(from: base, to: latest)
                if changes.isEmpty { Text("Nothing changed by 100 MB or more.") }
                List(changes) { change in
                    HStack {
                        VStack(alignment: .leading) {
                            Text(short(change.path)).lineLimit(1).truncationMode(.middle).help(change.path)
                            Text("\(change.before.map(formatBytes) ?? "under 100 MB or absent") → \(change.after.map(formatBytes) ?? "under 100 MB or gone")")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Text(signed(change.delta)).monospacedDigit().foregroundStyle(change.delta > 0 ? .orange : .green)
                        RevealButton(path: change.path)
                    }
                }
            } else {
                Text(latest == nil ? "No scan saved yet. Press Scan." : "Only one scan of this kind so far. Scan again later to see what grew.")
                Spacer()
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .onAppear { tools.summaries = model.scans.summaries() }
        .onChange(of: model.scanDate) { tools.summaries = model.scans.summaries() }
    }

    @ViewBuilder private func trend(_ latest: ScanStore.Summary) -> some View {
        let points = (earlier.reversed() + [latest]).map { (date: $0.date, used: $0.total) }
        Chart(points, id: \.date) { point in
            LineMark(x: .value("Date", point.date), y: .value("GB", Double(point.used) / 1e9))
            PointMark(x: .value("Date", point.date), y: .value("GB", Double(point.used) / 1e9))
        }
        .chartYScale(domain: .automatic(includesZero: false))
        .frame(height: 140)
        if let forecast = Forecast.of(points: points, free: model.volume.free) {
            if let days = forecast.daysLeft {
                Text("Growing about \(formatBytes(Int64(forecast.bytesPerDay))) a day. At that rate the disk is full in about \(days) day(s). A rough estimate from \(points.count) scans.")
            } else {
                Text("No steady growth across \(points.count) scans.")
            }
        } else {
            Text("An estimate of when the disk fills up needs three scans at least two days apart.").font(.caption).foregroundStyle(.secondary)
        }
    }

    private func signed(_ bytes: Int64) -> String { (bytes >= 0 ? "+" : "−") + formatBytes(abs(bytes)) }
}

struct ProjectsView: View {
    @EnvironmentObject var model: Model
    @EnvironmentObject var tools: Tools

    var body: some View {
        ToolPage(note: "Rebuildable folders (node_modules, build output, virtual environments) in projects whose own files have not changed for a while.") {
            VStack(alignment: .leading) {
                HStack {
                    Picker("Untouched for", selection: $tools.projectMonths) {
                        Text("3 months").tag(3)
                        Text("6 months").tag(6)
                        Text("1 year").tag(12)
                    }.fixedSize()
                    Button("Search") { search() }
                    Spacer()
                    MoveTicked(items: (tools.projects ?? []).map { ($0.path, $0.size) }) { done in
                        tools.projects?.removeAll { done.contains($0.path) }
                    }
                }
                if tools.projects?.isEmpty == true { Text("No old projects with rebuildable folders found.") }
                List(tools.projects ?? []) { item in
                    ItemRow(path: item.path, title: short(item.path),
                            note: "Project last changed \(day(item.lastChange)). \(item.rebuild)", size: item.size)
                }
            }
        }
    }

    private func search() {
        let months = tools.projectMonths, excluded = Exclusions(model.excluded)
        tools.extraTicks = []
        tools.work("Looking through your projects…", {
            Projects.find(olderThanMonths: months, excluded: excluded, cancelled: { Task.isCancelled })
        }) { tools.projects = $0 }
    }
}

struct ModelsView: View {
    @EnvironmentObject var model: Model
    @EnvironmentObject var tools: Tools

    var body: some View {
        let list = tools.models ?? []
        ToolPage(note: "AI models downloaded by Ollama, LM Studio and Hugging Face. LM Studio and Hugging Face models can go to Holding. Ollama models are removed with Ollama itself, which is permanent.") {
            VStack(alignment: .leading) {
                HStack {
                    Button(tools.models == nil ? "List models" : "Reload") { load() }
                    Spacer()
                    MoveTicked(items: list.filter { $0.tool != .ollama }.map { ($0.path, $0.size) },
                               warning: "Quit the app that uses them first. A model can be downloaded again only if it is still offered online.") { done in
                        tools.models?.removeAll { done.contains($0.path) }
                    }
                }
                if tools.models?.isEmpty == true { Text("No models found in the usual places.") }
                List {
                    ForEach([LocalModel.Tool.ollama, .lmStudio, .huggingFace], id: \.rawValue) { tool in
                        let mine = list.filter { $0.tool == tool }
                        if !mine.isEmpty {
                            Section(tool.rawValue) { ForEach(mine) { row($0) } }
                        }
                    }
                }
            }
        }
        .confirmationDialog("Permanently remove the Ollama model “\(tools.removingModel?.name ?? "")”?",
                            isPresented: Binding(get: { tools.removingModel != nil }, set: { if !$0 { tools.removingModel = nil } }),
                            presenting: tools.removingModel) { item in
            Button("Remove permanently", role: .destructive) { remove(item) }
            Button("Cancel", role: .cancel) {}
        } message: { item in
            Text("Runs `ollama rm \(item.name)` and frees about \(formatBytes(item.frees)). This cannot be undone.")
        }
    }

    private func row(_ item: LocalModel) -> some View {
        let date = item.modified.map { "Files last written \(day($0))." } ?? ""
        let shared = item.frees < item.size ? " Removing it frees \(formatBytes(item.frees)); the rest is shared." : ""
        return HStack {
            ItemRow(path: item.path, title: item.name, note: date + shared, size: item.size, tickable: item.tool != .ollama)
            if item.tool == .ollama { Button("Remove…") { tools.removingModel = item } }
        }
    }

    private func load() {
        tools.extraTicks = []
        tools.work("Reading your models…", { ModelStore.all() }) { tools.models = $0 }
    }

    private func remove(_ item: LocalModel) {
        guard let ollama = Command.find("ollama") else {
            model.message = Message(title: "Ollama not found", text: "Run `ollama rm \(item.name)` in Terminal.")
            return
        }
        let cleaner = model.cleaner
        tools.act({ () -> String? in
            do { try ModelStore.removeOllama(item, executable: ollama, cleaner: cleaner, source: "Remove button, AI models"); return nil }
            catch { return error.localizedDescription }
        }) { failure in
            if let failure { model.message = Message(title: "Not removed", text: failure + "\n\nOllama may need to be running.") }
            load()
        }
    }
}

struct InstallersView: View {
    @EnvironmentObject var model: Model
    @EnvironmentObject var tools: Tools

    var body: some View {
        ToolPage(note: "Installer files (.dmg, .pkg, .xip, .iso) and already unpacked archives in Downloads and on the Desktop. You usually do not need them, but check that the unpacked copy is complete or that you can download them again.") {
            VStack(alignment: .leading) {
                HStack {
                    Button("Search") {
                        let excluded = Exclusions(model.excluded)
                        tools.extraTicks = []
                        tools.work("Looking for installers…", {
                            Installers.find(excluded: excluded, cancelled: { Task.isCancelled })
                        }) { tools.installers = $0 }
                    }
                    Spacer()
                    MoveTicked(items: (tools.installers ?? []).map { ($0.path, $0.size) }) { done in
                        tools.installers?.removeAll { done.contains($0.path) }
                    }
                }
                if tools.installers?.isEmpty == true { Text("No installer files found.") }
                List(tools.installers ?? []) { f in
                    ItemRow(path: f.path, title: short(f.path), note: "\(f.dateKind) \(day(f.date))", size: f.size)
                }
            }
        }
    }
}

struct CloudView: View {
    @EnvironmentObject var model: Model
    @EnvironmentObject var tools: Tools

    var body: some View {
        let list = tools.cloudFiles ?? []
        let chosen = list.filter { tools.extraTicks.contains($0.path) }
        let total = formatBytes(chosen.reduce(0) { $0 + $1.size })
        ToolPage(note: "Frees space by removing the local copy of iCloud Drive files over 20 MB. They stay in iCloud and download again when opened. This looks inside iCloud Drive only when you press Search; Google Drive and other cloud folders are not covered.") {
            VStack(alignment: .leading) {
                HStack {
                    Button("Search iCloud Drive") { search() }
                    Spacer()
                    Button("Remove \(chosen.count) download(s) (\(total))…") { tools.confirmExtra = true }
                        .disabled(chosen.isEmpty)
                        .confirmationDialog("Remove the local copy of \(chosen.count) file(s)?", isPresented: $tools.confirmExtra) {
                            Button("Remove downloads") { remove(chosen) }
                            Button("Cancel", role: .cancel) {}
                        } message: {
                            Text("The files stay in iCloud. You need an internet connection to open them again.\n\n"
                                 + chosen.map { ($0.path as NSString).lastPathComponent }.joined(separator: "\n"))
                        }
                }
                if tools.cloudFiles?.isEmpty == true { Text("No large downloaded files that iCloud reports as fully uploaded.") }
                List(list) { f in
                    ItemRow(path: f.path, title: short(f.path), note: "Uploaded to iCloud", size: f.size)
                }
            }
        }
    }

    private func search() {
        // The iCloud root is normally left out of scans; this search is the user asking for it.
        let root = CloudDownloads.root()
        let excluded = Exclusions(model.excluded.filter { $0 != root })
        tools.extraTicks = []
        tools.work("Looking in iCloud Drive…", {
            CloudDownloads.find(excluded: excluded, cancelled: { Task.isCancelled })
        }) { tools.cloudFiles = $0 }
    }

    private func remove(_ files: [CloudFile]) {
        let cleaner = model.cleaner
        tools.act({ () -> [String] in
            files.compactMap { file in
                do { try CloudDownloads.remove(file, cleaner: cleaner, source: "Remove downloads, iCloud downloads"); return nil }
                catch { return "\((file.path as NSString).lastPathComponent): \(error.localizedDescription)" }
            }
        }) { failures in
            if !failures.isEmpty { model.message = Message(title: "Not all removed", text: failures.joined(separator: "\n")) }
            search()
        }
    }
}

struct SnapshotsView: View {
    @EnvironmentObject var model: Model
    @EnvironmentObject var tools: Tools

    var body: some View {
        ToolPage(note: "Local Time Machine snapshots. macOS removes them by itself when space runs low. Deleting one is permanent and you lose that restore point. macOS does not report their sizes.") {
            VStack(alignment: .leading) {
                Button("Reload") { load() }
                if tools.snapshots?.isEmpty == true { Text("No Time Machine snapshots on this Mac right now.") }
                List(tools.snapshots ?? [], id: \.self) { name in
                    HStack {
                        Text(name).textSelection(.enabled)
                        Spacer()
                        Button("Delete…") { tools.deletingSnapshot = name }
                    }
                }
            }
        }
        .onAppear { if tools.snapshots == nil && tools.busy == nil { load() } }
        .confirmationDialog("Permanently delete this snapshot?",
                            isPresented: Binding(get: { tools.deletingSnapshot != nil }, set: { if !$0 { tools.deletingSnapshot = nil } }),
                            presenting: tools.deletingSnapshot) { name in
            Button("Delete permanently", role: .destructive) { delete(name) }
            Button("Cancel", role: .cancel) {}
        } message: { name in
            Text("\(name)\n\nThis cannot be undone.")
        }
    }

    private func load() {
        tools.work("Reading snapshots…", { VolumeInfo.current().snapshots.filter { Snapshots.date(of: $0) != nil } }) {
            tools.snapshots = $0
        }
    }

    private func delete(_ name: String) {
        let cleaner = model.cleaner
        tools.act({ () -> String? in
            do { try Snapshots.delete(name, cleaner: cleaner, source: "Delete button, Snapshots"); return nil }
            catch { return error.localizedDescription }
        }) { failure in
            if let failure { model.message = Message(title: "Not deleted", text: failure) }
            model.volume = VolumeInfo.current()
            load()
        }
    }
}

struct CommandsView: View {
    @EnvironmentObject var tools: Tools

    private struct Entry: Identifiable {
        let tool: String
        let command: String
        let what: String
        var id: String { command }
    }

    private let entries = [
        Entry(tool: "brew", command: "brew cleanup -n", what: "Preview only: shows what Homebrew could remove."),
        Entry(tool: "brew", command: "brew cleanup", what: "Removes old versions and downloads. Permanent."),
        Entry(tool: "docker", command: "docker system df", what: "Preview only: shows what Docker's space is used by."),
        Entry(tool: "docker", command: "docker system prune", what: "Removes stopped containers, unused networks, dangling images and build cache. Permanent; asks first."),
        Entry(tool: "xcrun", command: "xcrun simctl delete unavailable", what: "Removes simulators that no longer work with your Xcode. Permanent."),
        Entry(tool: "npm", command: "npm cache clean --force", what: "Empties npm's download cache."),
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Cleanup commands of tools you have installed. The cleanup commands are for you to run: copy one, paste it into Terminal and decide there.")
                .foregroundStyle(.secondary)
            List(entries.filter { Command.find($0.tool) != nil }) { entry in
                HStack {
                    VStack(alignment: .leading) {
                        Text(entry.command).font(.system(.body, design: .monospaced)).textSelection(.enabled)
                        Text(entry.what).font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("Copy") { copy(entry.command) }
                }
            }
            HStack {
                Button(tools.developer == nil ? "Check what Docker, Homebrew and git use" : "Ask again") {
                    let excluded = Exclusions(tools.model.excluded)
                    tools.work("Asking…", { DeveloperTools.check() + GitRepos.find(excluded: excluded, cancelled: { Task.isCancelled }) }) {
                        tools.developer = $0
                    }
                }
                .disabled(tools.busy != nil)
                if let busy = tools.busy { ProgressView().controlSize(.small); Text(busy) }
            }
            if let sections = tools.developer {
                List {
                    ForEach(sections) { section in
                        Section(section.title) {
                            ForEach(section.rows) {
                                Text($0.value.isEmpty ? $0.title : "\($0.value)  \($0.path ?? $0.title)")
                                    .font(.system(.caption, design: .monospaced)).textSelection(.enabled).help($0.note)
                            }
                        }
                    }
                }
            }
        }.padding(12)
    }
}
