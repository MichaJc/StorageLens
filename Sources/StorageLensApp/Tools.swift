import AppKit
import CoreServices
import StorageCore

/// State and actions of the cleaning and checking tools. Every removal goes to Holding.
@MainActor
final class Tools: ObservableObject {
    unowned let model: Model
    init(model: Model) { self.model = model }

    @Published var busy: String?
    // Safe clean
    @Published var safeItems: [SafeClean.Item] = []
    @Published var safeSearched = false
    @Published var confirmClean = false
    @Published var confirmDeleteCleaned = false
    /// Items moved by the latest run, so "delete now" touches only those.
    @Published var justCleaned: [HeldItem] = []
    // Uninstaller
    @Published var apps: [AppInfo] = []
    @Published var leftovers: [RelatedFile] = []
    @Published var app: AppInfo?
    @Published var appSize: Int64 = 0
    @Published var related: [RelatedFile] = []
    @Published var refusal: String?
    @Published var ticked = Set<String>()
    @Published var removeApp = true
    @Published var confirmUninstall = false
    // Files
    @Published var duplicates: [DuplicateGroup] = []
    @Published var duplicatesSearched = false
    @Published var oldFiles: [FileEntry] = []
    @Published var oldSearched = false
    @Published var months = 12
    @Published var fileTicks = Set<String>()
    @Published var confirmFiles = false
    // Checks
    @Published var startup: [StartupItem] = []
    @Published var usage: [Usage] = []
    @Published var seconds = 15
    @Published var quitting: Usage?
    @Published var history: [HistoryEntry] = []
    // Newer tools. Nothing is ever ticked for the user.
    @Published var changes: [ScanStore.Change] = []
    @Published var summaries: [ScanStore.Summary] = []
    @Published var compareWith: Date?
    @Published var projects: [ProjectArtifact]?
    @Published var projectMonths = 6
    @Published var models: [LocalModel]?
    @Published var removingModel: LocalModel?
    @Published var installers: [FileEntry]?
    @Published var cloudFiles: [CloudFile]?
    @Published var snapshots: [String]?
    @Published var deletingSnapshot: String?
    @Published var extraTicks = Set<String>()
    @Published var confirmExtra = false
    @Published var reports: [Pane: [InsightSection]] = [:]
    @Published var searchText = ""
    @Published var searchKind = NodeSearch.Kind.all
    @Published var searchMinimum: Int64 = 0
    @Published var appUsage: [AppUsage]?
    @Published var appSort = "Size"
    @Published var captures: [FileEntry]?
    @Published var startupChanges: [String: StartupMemory.Change] = [:]
    @Published var similar: [DuplicateGroup]?
    @Published var savings: [Savings.Source]?
    @Published var developer: [InsightSection]?
    @Published var attention: [Checkup.Item]?
    @Published var checkingAttention = false
    @Published var sidebarFilter = ""
    @Published var searchScan = false
    @Published var liveText = ""
    @Published var liveHits: [FindNow.Hit]?
    // Memory
    @Published var memory: MemoryState?
    @Published var memoryApps: [MemoryApp] = []
    @Published var memoryTicks = Set<String>()
    @Published var confirmQuit = false

    private var task: Task<Void, Never>?

    var running: Set<String> {
        Set(NSWorkspace.shared.runningApplications.flatMap { [$0.bundleIdentifier, $0.localizedName].compactMap { $0 } })
    }

    func work<T: Sendable>(_ text: String, _ job: @escaping @Sendable () -> T, then: @escaping (T) -> Void) {
        busy = text
        task = Task {
            let worker = Task.detached(priority: .userInitiated) { job() }
            let value = await withTaskCancellationHandler { await worker.value } onCancel: { worker.cancel() }
            busy = nil
            if !Task.isCancelled { then(value) }
        }
    }

    /// For actions that change things: no Cancel button, because they cannot be stopped halfway.
    func act<T: Sendable>(_ job: @escaping @Sendable () -> T, then: @escaping (T) -> Void) {
        model.working = true
        Task {
            let value = await Task.detached(priority: .userInitiated) { job() }.value
            model.working = false
            then(value)
        }
    }

    func cancel() {
        task?.cancel()
        busy = nil
    }

    /// Moves paths to Holding and reports. Returns what was moved.
    func hold(_ items: [(path: String, size: Int64)], app: String? = nil,
                      then: @escaping ([HeldItem], [String]) -> Void) {
        let cleaner = model.cleaner, running = running.union(SafeClean.processNames())
        let uninstaller = Uninstaller(rules: model.rules)
        model.working = true
        let source = model.pane.rawValue
        Task {
            let outcome: ([HeldItem], [String]) = await Task.detached {
                var moved: [HeldItem] = [], failed: [String] = []
                for item in items {
                    do {
                        if item.path == app {
                            moved.append(try cleaner.holdApp(item.path, size: item.size, uninstaller: uninstaller, running: running, source: source))
                        } else {
                            moved.append(try cleaner.hold(item.path, size: item.size, running: running, source: source))
                        }
                    } catch {
                        var reason = error.localizedDescription
                        if item.path == app { reason += " If macOS denies permission, drag the app to the Trash in Finder." }
                        failed.append("\((item.path as NSString).lastPathComponent): \(reason)")
                        // If the app itself cannot go, its files stay too.
                        if item.path == app { break }
                    }
                }
                return (moved, failed)
            }.value
            model.working = false
            model.held = cleaner.held()
            then(outcome.0, outcome.1)
        }
    }

    func report(_ moved: [HeldItem], _ failed: [String]) {
        var text = "\(formatBytes(moved.reduce(0) { $0 + $1.size })) moved to Holding. Space is freed when you delete it there."
        if !failed.isEmpty { text += "\n\nNot moved:\n" + failed.joined(separator: "\n") }
        model.message = Message(title: "Done", text: text)
    }

    // MARK: Safe clean

    func findSafe() {
        let rules = model.rules, running = running, excluded = Exclusions(model.excluded)
        justCleaned = []
        work("Looking for things that can safely be rebuilt…", {
            SafeClean.find(rules: rules, running: running.union(SafeClean.processNames()), excluded: excluded)
        }) { self.safeItems = $0; self.safeSearched = true }
    }

    func cleanSafe() {
        hold(safeItems.map { ($0.path, $0.size) }) { moved, failed in
            self.justCleaned = moved
            let done = Set(moved.map { $0.originalPath })
            self.safeItems.removeAll { done.contains($0.path) }
            if !failed.isEmpty { self.report(moved, failed) }
        }
    }

    func deleteJustCleaned() {
        model.purge(justCleaned, source: "Delete these, Safe clean")
        justCleaned = []
    }

    // MARK: Uninstaller

    func loadApps() {
        let un = Uninstaller(rules: model.rules)
        app = nil
        work("Reading your apps and looking for leftovers…", {
            (un.apps(), un.leftovers { LSCopyApplicationURLsForBundleIdentifier($0 as CFString, nil) != nil })
        }) { self.apps = $0.0; self.leftovers = $0.1; self.ticked = [] }
    }

    func choose(_ info: AppInfo) {
        let un = Uninstaller(rules: model.rules)
        work("Looking for files of \(info.name)…", { (un.related(info), un.refusal(info), un.appSize(info)) }) {
            self.app = info
            self.related = $0.0
            self.refusal = $0.1
            self.appSize = $0.2
            self.ticked = $0.1 == nil ? Set($0.0.filter { $0.certain }.map { $0.path }) : []
            self.removeApp = true
        }
    }

    var uninstallItems: [(path: String, size: Int64)] {
        if let app {
            let files = related.filter { ticked.contains($0.path) }.map { ($0.path, $0.size) }
            return (removeApp ? [(app.path, appSize)] : []) + files
        }
        return leftovers.filter { ticked.contains($0.path) }.map { ($0.path, $0.size) }
    }

    func uninstall() {
        if let app, running.contains(app.bundleID) {
            model.message = Message(title: "Quit the app first", text: "\(app.name) is running.")
            return
        }
        hold(uninstallItems, app: app?.path) { moved, failed in
            let done = Set(moved.map { $0.originalPath })
            self.related.removeAll { done.contains($0.path) }
            self.leftovers.removeAll { done.contains($0.path) }
            self.apps.removeAll { done.contains($0.path) }
            if let app = self.app, done.contains(app.path) { self.app = nil }
            self.ticked = []
            self.report(moved, failed)
        }
    }

    // MARK: Duplicates and old files

    func findDuplicates() {
        let roots = FileSearch.defaultRoots(), excluded = Exclusions(model.excluded)
        fileTicks = []
        work("Comparing files on this Mac…", {
            FileSearch.duplicates(roots, excluded: excluded, cancelled: { Task.isCancelled })
        }) { self.duplicates = $0; self.duplicatesSearched = true }
    }

    func findOld() {
        let roots = FileSearch.defaultRoots(), excluded = Exclusions(model.excluded), months = months
        fileTicks = []
        work("Looking for large files you have not used…", {
            FileSearch.old(roots, months: months, excluded: excluded, cancelled: { Task.isCancelled })
        }) { self.oldFiles = $0; self.oldSearched = true }
    }

    func tickDuplicate(_ path: String, in group: DuplicateGroup) {
        if fileTicks.remove(path) != nil { return }
        if group.mayRemove(fileTicks.union([path])) { fileTicks.insert(path) }
        else { model.message = Message(title: "One copy stays", text: "At least one copy of each file is always kept.") }
    }

    var tickedFiles: [FileEntry] {
        (model.pane == .duplicates ? duplicates.flatMap { $0.files } : oldFiles).filter { fileTicks.contains($0.path) }
    }

    func moveFiles() {
        // For duplicates, check again that a kept copy is still there and nothing changed.
        let files = model.pane == .duplicates ? duplicates.flatMap { $0.removable(fileTicks) } : tickedFiles
        let skipped = tickedFiles.count - files.count
        hold(files.map { ($0.path, $0.size) }) { moved, failed in
            let done = Set(moved.map { $0.originalPath })
            self.oldFiles.removeAll { done.contains($0.path) }
            self.duplicates = self.duplicates.compactMap { group in
                let rest = group.files.filter { !done.contains($0.path) }
                guard rest.count > 1 else { return nil }
                return DuplicateGroup(files: rest, reclaimable: group.reclaimable * Int64(rest.count - 1) / Int64(group.files.count - 1))
            }
            self.fileTicks = []
            self.report(moved, failed + (skipped > 0 ? ["\(skipped) file(s) changed since the search. Search again."] : []))
        }
    }

    // MARK: Checks

    func checkStartup() {
        let memory = StartupMemory(url: model.cleaner.holding.deletingLastPathComponent().appendingPathComponent("startup-seen.json"))
        work("Checking what starts by itself…", { SecurityCheck.startupItems() }) {
            self.startup = $0
            self.startupChanges = memory.differences($0)
            memory.remember($0)
        }
    }

    func measure() {
        let windowed = Set(NSWorkspace.shared.runningApplications.filter { $0.activationPolicy == .regular }
            .compactMap { $0.bundleURL?.path })
        let seconds = Double(seconds)
        busy = "Measuring for \(Int(seconds)) seconds. Use your Mac as usual…"
        task = Task {
            let result = await ActivityMonitor.measure(seconds: seconds, windowed: windowed)
            if Task.isCancelled { return }
            usage = result
            busy = nil
        }
    }

    func quit(_ item: Usage) {
        let matches = NSWorkspace.shared.runningApplications.filter { $0.bundleURL?.path == item.path }
        if matches.isEmpty {
            model.message = Message(title: "Cannot quit it here", text: "This is a background process. Use Activity Monitor.")
        }
        matches.forEach {
            let asked = $0.terminate()
            model.cleaner.history.add(.quit, item.path, source: "Activity", failure: asked ? nil : "The app did not accept the request.")
        }
    }
}
