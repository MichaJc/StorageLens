import SwiftUI
import StorageCore

/// Title text, then either a progress indicator or the content.
struct ToolPage<Content: View>: View {
    @EnvironmentObject var tools: Tools
    let note: String
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(note).foregroundStyle(.secondary)
            if let busy = tools.busy {
                VStack(spacing: 10) {
                    ProgressView()
                    Text(busy).foregroundStyle(.secondary)
                    Button("Cancel") { tools.cancel() }
                }.frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                content.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }
        }.padding(12)
    }
}

private func short(_ path: String) -> String { (path as NSString).abbreviatingWithTildeInPath }

struct RevealButton: View {
    @EnvironmentObject var model: Model
    let path: String
    var body: some View {
        Button { model.reveal(path) } label: { Image(systemName: "magnifyingglass") }
            .buttonStyle(.borderless).help("Reveal in Finder")
    }
}

struct Tick: View {
    let on: Bool
    let toggle: () -> Void
    var body: some View {
        Toggle("", isOn: Binding(get: { on }, set: { _ in toggle() })).labelsHidden()
    }
}

struct SafeCleanView: View {
    @EnvironmentObject var tools: Tools

    var body: some View {
        let total = tools.safeItems.reduce(0) { $0 + $1.size }
        ToolPage(note: "Only caches, logs and build output that are rebuilt or downloaded again by themselves. Anything whose app is running is left out. The first start of an app afterwards may be slower.") {
            VStack(alignment: .leading) {
                HStack {
                    Button(tools.safeSearched ? "Search again" : "Find safe items") { tools.findSafe() }
                    Spacer()
                    if !tools.safeItems.isEmpty {
                        Button("Clean \(formatBytes(total))…") { tools.confirmClean = true }.buttonStyle(.borderedProminent)
                    }
                }
                if !tools.justCleaned.isEmpty {
                    HStack {
                        Text("\(formatBytes(tools.justCleaned.reduce(0) { $0 + $1.size })) is now in Holding and can be restored there.")
                        Spacer()
                        Button("Delete these permanently…") { tools.confirmDeleteCleaned = true }
                            .confirmationDialog("Permanently delete the \(tools.justCleaned.count) items just cleaned?",
                                                isPresented: $tools.confirmDeleteCleaned) {
                                Button("Delete permanently", role: .destructive) { tools.deleteJustCleaned() }
                                Button("Cancel", role: .cancel) {}
                            } message: { Text("This cannot be undone.") }
                    }.padding(10).background(Color.green.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
                }
                if tools.safeSearched && tools.safeItems.isEmpty { Text("Nothing to clean right now.") }
                List(tools.safeItems) { item in
                    HStack {
                        VStack(alignment: .leading) {
                            Text(short(item.path)).lineLimit(1).truncationMode(.middle)
                            Text(item.reason).font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Text(formatBytes(item.size)).monospacedDigit()
                        RevealButton(path: item.path)
                    }
                }
            }
        }
        .confirmationDialog("Move \(tools.safeItems.count) items, \(formatBytes(total)), to Holding?", isPresented: $tools.confirmClean) {
            Button("Move to Holding") { tools.cleanSafe() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Nothing is deleted yet. Afterwards you can delete exactly these items with one more click.")
        }
    }
}

struct UninstallView: View {
    @EnvironmentObject var tools: Tools

    var body: some View {
        let items = tools.uninstallItems
        ToolPage(note: "Removes an app with its files, or leftovers of apps that are gone. Everything goes to Holding.") {
            VStack(alignment: .leading) {
                HStack {
                    Button(tools.apps.isEmpty ? "Load apps" : "Reload") { tools.loadApps() }
                    if tools.app != nil { Button("Back to list") { tools.app = nil; tools.ticked = [] } }
                    Spacer()
                    if !items.isEmpty {
                        Button("Move \(items.count) item(s) to Holding…") { tools.confirmUninstall = true }.buttonStyle(.borderedProminent)
                    }
                }
                if let app = tools.app { detail(app) } else { list }
            }
        }
        .confirmationDialog("Move \(items.count) item(s), \(formatBytes(items.reduce(0) { $0 + $1.size })), to Holding?",
                            isPresented: $tools.confirmUninstall) {
            Button("Move to Holding") { tools.uninstall() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(items.map { short($0.path) }.joined(separator: "\n"))
        }
    }

    private var list: some View {
        List {
            if !tools.leftovers.isEmpty {
                Section("Possible leftovers (no installed app found; check before ticking)") {
                    ForEach(tools.leftovers) { file($0) }
                }
            }
            Section("Apps") {
                ForEach(tools.apps) { app in
                    HStack {
                        VStack(alignment: .leading) {
                            Text(app.name)
                            Text(app.path).font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button("Choose") { tools.ticked = []; tools.choose(app) }
                    }
                }
            }
        }
    }

    private func detail(_ app: AppInfo) -> some View {
        List {
            if let refusal = tools.refusal {
                Label("\(app.name) cannot be uninstalled here. \(refusal)", systemImage: "hand.raised.fill").foregroundStyle(.orange)
            } else {
                HStack {
                    Tick(on: tools.removeApp) { tools.removeApp.toggle() }
                    Text("\(app.name).app").bold()
                    Spacer()
                    Text(formatBytes(tools.appSize)).monospacedDigit()
                    RevealButton(path: app.path)
                }
                ForEach(tools.related) { file($0) }
            }
        }
    }

    private func file(_ f: RelatedFile) -> some View {
        HStack {
            Tick(on: tools.ticked.contains(f.path)) {
                if tools.ticked.remove(f.path) == nil { tools.ticked.insert(f.path) }
            }
            VStack(alignment: .leading) {
                Text(short(f.path)).lineLimit(1).truncationMode(.middle)
                Text(f.note).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Text(formatBytes(f.size)).monospacedDigit()
            RevealButton(path: f.path)
        }
    }
}

/// Button and confirmation shared by the two file tools.
struct MoveFilesButton: View {
    @EnvironmentObject var tools: Tools

    var body: some View {
        let files = tools.tickedFiles
        if !files.isEmpty {
            Button("Move \(files.count) file(s) to Holding…") { tools.confirmFiles = true }
                .buttonStyle(.borderedProminent)
                .confirmationDialog("Move \(files.count) file(s), \(formatBytes(files.reduce(0) { $0 + $1.size })), to Holding?",
                                    isPresented: $tools.confirmFiles) {
                    Button("Move to Holding") { tools.moveFiles() }
                    Button("Cancel", role: .cancel) {}
                } message: {
                    Text(files.prefix(15).map { short($0.path) }.joined(separator: "\n") + (files.count > 15 ? "\n…" : ""))
                }
        }
    }
}

struct FileRow: View {
    let file: FileEntry
    let on: Bool
    let toggle: () -> Void

    var body: some View {
        HStack {
            Tick(on: on, toggle: toggle)
            VStack(alignment: .leading) {
                Text(short(file.path)).lineLimit(1).truncationMode(.middle).help(file.path)
                Text("Last \(file.dateKind) \(file.date.formatted(date: .abbreviated, time: .omitted))")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Text(formatBytes(file.size)).monospacedDigit()
            RevealButton(path: file.path)
        }
    }
}

struct DuplicatesView: View {
    @EnvironmentObject var tools: Tools

    var body: some View {
        ToolPage(note: "Finds identical files of 1 MB or more in Desktop, Documents, Downloads, Movies, Music and Pictures. Contents are compared on this Mac only. Apps, photo libraries, hidden and cloud-only files are skipped.") {
            VStack(alignment: .leading) {
                HStack {
                    Button(tools.duplicatesSearched ? "Search again" : "Find duplicates") { tools.findDuplicates() }
                    Spacer()
                    MoveFilesButton()
                }
                if tools.duplicatesSearched {
                    Text(tools.duplicates.isEmpty ? "No duplicates found."
                         : "Up to \(formatBytes(tools.duplicates.reduce(0) { $0 + $1.reclaimable })) could be freed. Projects may rely on a copy, so check before ticking.")
                }
                List(tools.duplicates) { group in
                    Section("\(group.files.count) copies · frees about \(formatBytes(group.reclaimable))") {
                        ForEach(group.files) { f in
                            FileRow(file: f, on: tools.fileTicks.contains(f.path)) { tools.tickDuplicate(f.path, in: group) }
                        }
                    }
                }
            }
        }
    }
}

struct OldFilesView: View {
    @EnvironmentObject var tools: Tools

    var body: some View {
        ToolPage(note: "Files over 50 MB in your personal folders that were neither changed nor, as far as Spotlight knows, opened for a long time.") {
            VStack(alignment: .leading) {
                HStack {
                    Picker("Not used for", selection: $tools.months) {
                        Text("3 months").tag(3)
                        Text("6 months").tag(6)
                        Text("1 year").tag(12)
                        Text("2 years").tag(24)
                    }.fixedSize()
                    Button("Search") { tools.findOld() }
                    Spacer()
                    MoveFilesButton()
                }
                if tools.oldSearched && tools.oldFiles.isEmpty { Text("Nothing that old.") }
                List(tools.oldFiles) { f in
                    FileRow(file: f, on: tools.fileTicks.contains(f.path)) {
                        if tools.fileTicks.remove(f.path) == nil { tools.fileTicks.insert(f.path) }
                    }
                }
            }
        }
    }
}

struct SecurityView: View {
    @EnvironmentObject var tools: Tools

    var body: some View {
        ToolPage(note: "This is not a virus scanner. It lists programs that start by themselves and flags unusual ones; most flags are harmless. macOS's own XProtect (version \(SecurityCheck.xprotectVersion)) scans for known malware. Nothing here is changed.") {
            VStack(alignment: .leading) {
                HStack {
                    Button("Check") { tools.checkStartup() }
                    Button("Open Login Items settings") {
                        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.LoginItems-Settings.extension")!)
                    }
                }
                if !tools.startup.isEmpty {
                    Text("\(tools.startup.filter { $0.suspicious }.count) of \(tools.startup.count) items are worth a look. Apps' own login items are only visible in System Settings.")
                }
                List(tools.startup) { item in
                    HStack(alignment: .top) {
                        Image(systemName: item.suspicious ? "exclamationmark.triangle.fill"
                              : item.signature == .unreadable ? "questionmark.circle" : "checkmark.circle")
                            .foregroundStyle(item.suspicious ? Color.orange : item.signature == .unreadable ? .secondary : .green)
                        VStack(alignment: .leading) {
                            HStack {
                                Text(item.label).bold()
                                if let change = tools.startupChanges[item.plist] {
                                    Text("\(change.rawValue) since the last check").font(.caption).bold().foregroundStyle(.blue)
                                }
                            }
                            Text(item.program).font(.caption).textSelection(.enabled)
                            Text(([item.signature.label, item.signer].compactMap { $0 }).joined(separator: " · "))
                                .font(.caption).foregroundStyle(.secondary)
                            ForEach(item.warnings, id: \.self) { Text($0).font(.caption).foregroundStyle(.orange) }
                        }
                        Spacer()
                        RevealButton(path: item.plist)
                    }
                }
            }
        }
    }
}

struct ActivityView: View {
    @EnvironmentObject var tools: Tools

    var body: some View {
        ToolPage(note: "Measures processor, memory and SSD writes per app. A flag means heavy use, not proof of abuse: video exports, AI models or indexing are heavy on purpose. SSD writes of system processes need admin rights and are not shown; graphics and network use are not measured.") {
            VStack(alignment: .leading) {
                HStack {
                    Picker("Measure for", selection: $tools.seconds) {
                        Text("15 seconds").tag(15)
                        Text("1 minute").tag(60)
                        Text("5 minutes").tag(300)
                    }.fixedSize()
                    Button("Start") { tools.measure() }
                    Button("Open Activity Monitor") {
                        NSWorkspace.shared.open(URL(fileURLWithPath: "/System/Applications/Utilities/Activity Monitor.app"))
                    }
                }
                List(tools.usage.prefix(60)) { u in
                    HStack(alignment: .top) {
                        Image(systemName: u.flags.isEmpty ? "circle" : "exclamationmark.triangle.fill")
                            .foregroundStyle(u.flags.isEmpty ? Color.secondary : Color.orange)
                        VStack(alignment: .leading) {
                            Text(u.name).bold().help(u.path)
                            ForEach(u.flags, id: \.self) { Text($0).font(.caption).foregroundStyle(.orange) }
                        }
                        Spacer()
                        Text("CPU \(Int(u.cpu))% · RAM \(formatBytes(u.memory)) · wrote \(u.diskKnown ? formatBytes(u.written) : "needs admin")")
                            .font(.callout).monospacedDigit()
                        RevealButton(path: u.path)
                        Button("Quit…") { tools.quitting = u }.controlSize(.small).disabled(!u.hasWindow)
                    }
                }
            }
        }
        .confirmationDialog("Quit \(tools.quitting?.name ?? "")?",
                            isPresented: Binding(get: { tools.quitting != nil }, set: { if !$0 { tools.quitting = nil } })) {
            let item = tools.quitting
            Button("Quit") { if let item { tools.quit(item) } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("The app is asked to quit normally. Save your work first.")
        }
    }
}
