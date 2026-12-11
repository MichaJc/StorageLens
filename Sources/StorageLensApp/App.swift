import SwiftUI
import StorageCore

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        !UserDefaults.standard.bool(forKey: MenuBarSetting.on)
    }
}

@main
struct StorageLensApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var delegate
    @StateObject private var model = Model()
    @StateObject private var space = FreeSpace()
    @AppStorage(MenuBarSetting.on) private var menuBar = false

    var body: some Scene {
        Window("StorageLens", id: "main") {
            RootView()
                .environmentObject(model)
                .environmentObject(model.tools)
                .frame(minWidth: 940, minHeight: 600)
                .onAppear { model.start() }
        }
        .commands {
            CommandGroup(after: .appInfo) {
                Button("Check for Updates…") { model.checkForUpdates(manual: true) }
            }
            CommandGroup(before: .help) {
                Button("Setup Guide…") { model.setupPage = 0 }
            }
        }
        MenuBarExtra(isInserted: $menuBar) {
            MenuBarMenu(space: space, model: model)
        } label: {
            MenuBarLabel(space: space)
        }
    }
}

struct RootView: View {
    @EnvironmentObject var model: Model
    @EnvironmentObject var tools: Tools
    @AppStorage("showStorage") private var showStorage = true
    @AppStorage("showClean") private var showClean = true
    @AppStorage("showMac") private var showMac = true

    var body: some View {
        NavigationSplitView {
            List(selection: Binding<Pane?>(get: { model.pane }, set: { if let p = $0 { model.pane = p } })) {
                // Built like the rows of the groups below: those are known to be clickable.
                Section {
                    ForEach([Pane.overview, .savings, .holding, .history]) { row($0) }
                }
                group("Storage", $showStorage, [.space, .hogs, .search, .explorer, .large, .grew, .suggestions, .folders])
                group("Clean", $showClean, [.clean, .uninstall, .duplicates, .similar, .old, .projects, .models,
                                            .installers, .captures, .icloud, .snapshots, .commands])
                group("This Mac", $showMac, [.slow, .network, .health, .security, .browsers, .privacy, .crashes, .awake, .backup, .spotlight, .activity,
                                             .appInsights, .memory, .advisor])
            }
            .listStyle(.sidebar)
            .navigationSplitViewColumnWidth(190)
        } detail: {
            VStack(spacing: 0) {
                if model.restored, !model.scanning, let date = model.scanDate,
                   [.overview, .explorer, .large, .suggestions].contains(model.pane) || model.pane == .search && tools.searchScan {
                    Text("Showing the scan from \(date.formatted(date: .abbreviated, time: .shortened)). Sizes may be out of date; press Rescan for current ones.")
                        .font(.callout).frame(maxWidth: .infinity).padding(6).background(Color.orange.opacity(0.12))
                }
                content.frame(maxWidth: .infinity, maxHeight: .infinity)
                if model.asking {
                    HStack {
                        ProgressView().controlSize(.small)
                        Text("Waiting for Claude…")
                        Spacer()
                        Button("Cancel") { model.advisorTask?.cancel() }
                    }.padding(10).background(.bar)
                }
                if !model.selected.isEmpty { SelectionBar() }
            }
            .navigationTitle(model.pane.rawValue)
            .sheet(isPresented: Binding(get: { model.setupPage != nil }, set: { if !$0 { model.setupPage = nil } })) {
                SetupGuide().environmentObject(model)
            }
            .toolbar {
                Picker("Scan", selection: $model.wholeDisk) {
                    Text("Whole disk").tag(true)
                    Text("Home folder").tag(false)
                }
                .pickerStyle(.segmented)
                .disabled(model.scanning)
                if model.scanning {
                    Button("Stop") { model.cancelScan() }
                } else {
                    Button(model.result == nil ? "Scan" : "Rescan") { model.scan() }
                        .keyboardShortcut("r")
                }
            }
        }
        .disabled(model.working)
        .sheet(item: $model.pending) { SendSheet(request: $0) }
        .overlay { if model.working { ProgressView("Working…").padding(24).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10)) } }
        .alert(item: $model.message) { Alert(title: Text($0.title), message: Text($0.text)) }
    }

    private func group(_ title: String, _ shown: Binding<Bool>, _ panes: [Pane]) -> some View {
        Section(isExpanded: shown) {
            ForEach(panes) { row($0) }
        } header: {
            Text(title)
        }
    }

    private func row(_ pane: Pane) -> some View {
        Label(pane.rawValue, systemImage: pane.icon).tag(pane)
            .badge(pane == .holding ? model.held.count : 0)
    }

    @ViewBuilder private var content: some View {
        if [.space, .hogs, .health, .privacy, .crashes, .awake, .browsers, .backup, .spotlight, .slow, .network].contains(model.pane) {
            ReportView(pane: model.pane)
        } else if model.pane == .search {
            SearchView()
        } else if model.pane == .appInsights {
            AppInsightsView()
        } else if model.pane == .captures {
            CapturesView()
        } else if model.pane == .savings {
            SavingsView()
        } else if model.pane == .similar {
            SimilarView()
        } else if model.pane == .grew {
            GrewView()
        } else if model.pane == .projects {
            ProjectsView()
        } else if model.pane == .models {
            ModelsView()
        } else if model.pane == .installers {
            InstallersView()
        } else if model.pane == .icloud {
            CloudView()
        } else if model.pane == .snapshots {
            SnapshotsView()
        } else if model.pane == .commands {
            CommandsView()
        } else if model.pane == .history {
            HistoryView()
        } else if model.pane == .clean {
            SafeCleanView()
        } else if model.pane == .uninstall {
            UninstallView()
        } else if model.pane == .duplicates {
            DuplicatesView()
        } else if model.pane == .old {
            OldFilesView()
        } else if model.pane == .security {
            SecurityView()
        } else if model.pane == .activity {
            ActivityView()
        } else if model.pane == .memory {
            MemoryView()
        } else if model.pane == .folders {
            FoldersView()
        } else if model.pane == .holding {
            HoldingView()
        } else if model.scanning {
            VStack(spacing: 12) {
                ProgressView()
                Text(model.progress).font(.callout).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
            }.padding(40)
        } else if model.pane == .advisor {
            AdvisorView()
        } else if model.pane == .overview {
            OverviewView()
        } else if model.result == nil {
            Text("Press Scan to look at your storage. Scanning only reads; it changes nothing.")
                .foregroundStyle(.secondary).padding()
        } else if model.pane == .explorer {
            ExplorerView()
        } else if model.pane == .suggestions {
            FindingList(findings: model.analysis.findings,
                        caption: "Items over 50 MB that the rulebook knows. Green can be rebuilt; orange needs your judgement.")
        } else {
            FindingList(findings: model.analysis.largeFiles, caption: "Your largest files.")
        }
    }
}

struct SelectionBar: View {
    @EnvironmentObject var model: Model

    var body: some View {
        HStack {
            Text("\(model.selected.count) selected · \(formatBytes(model.selectedSize))").bold()
            Spacer()
            Button("Clear") { model.selected = [:] }
            Button("Ask Claude…") { model.askClaude(about: model.selectedNodes) }.disabled(model.asking)
            Button("Move to Holding…") { model.confirmMove = true }.buttonStyle(.borderedProminent)
        }
        .padding(10)
        .background(.bar)
        .sheet(isPresented: $model.confirmMove) { ConfirmSheet() }
    }
}

struct ConfirmSheet: View {
    @EnvironmentObject var model: Model

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Move \(formatBytes(model.selectedSize)) to Holding?").font(.title3).bold()
            Text("Nothing is deleted. You can restore each item later. Space is freed only when you delete it from Holding.")
                .foregroundStyle(.secondary)
            List(model.selectedNodes) { node in
                let verdict = model.rules.verdict(for: node.path)
                HStack(alignment: .top) {
                    SafetyDot(safety: verdict.safety).padding(.top, 3)
                    VStack(alignment: .leading) {
                        Text(Rulebook.logical(node.path)).textSelection(.enabled)
                        Text("\(verdict.title): \(verdict.advice)").font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Text(formatBytes(node.size)).monospacedDigit()
                }
            }
            HStack {
                Spacer()
                Button("Cancel") { model.confirmMove = false }.keyboardShortcut(.cancelAction)
                Button("Move to Holding") {
                    model.confirmMove = false
                    model.moveSelected()
                }
            }
        }
        .padding()
        .frame(width: 640, height: 420)
    }
}
