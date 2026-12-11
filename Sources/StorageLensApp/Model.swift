import AppKit
import StorageCore

enum Pane: String, CaseIterable, Identifiable {
    case overview = "Overview", folders = "Folders", explorer = "Explorer", suggestions = "Suggestions",
         large = "Large files", grew = "What grew", projects = "Old projects", models = "AI models",
         installers = "Installers", icloud = "iCloud downloads", snapshots = "Snapshots", commands = "Tool commands", advisor = "Advisor", holding = "Holding", history = "History",
         clean = "Safe clean", uninstall = "Uninstaller", duplicates = "Duplicates", old = "Old files",
         security = "Security check", space = "Where is the rest?", hogs = "Hidden space", health = "Health check",
         privacy = "Permissions", crashes = "Crashes", awake = "Sleep & network", search = "Search", appInsights = "App insights", captures = "Screenshots", similar = "Similar photos", backup = "Backup contents", spotlight = "Spotlight", browsers = "Browsers & web", savings = "Free up space", slow = "Why is it slow?", network = "Network check", activity = "Activity", memory = "Memory"
    var id: Pane { self }   // must match the list's selection type
    var icon: String {
        switch self {
        case .overview: "chart.bar.fill"
        case .folders: "folder.badge.gearshape"
        case .explorer: "chart.pie.fill"
        case .suggestions: "sparkles"
        case .large: "doc.fill"
        case .backup: "externaldrive.badge.timemachine"
        case .spotlight: "sparkle.magnifyingglass"
        case .browsers: "globe"
        case .slow: "tortoise.fill"
        case .network: "wifi"
        case .savings: "arrow.down.circle.fill"
        case .similar: "photo.stack.fill"
        case .search: "magnifyingglass"
        case .appInsights: "square.grid.2x2.fill"
        case .captures: "camera.viewfinder"
        case .space: "questionmark.folder.fill"
        case .hogs: "eye.slash.fill"
        case .health: "heart.text.square.fill"
        case .privacy: "hand.raised.fill"
        case .crashes: "bolt.trianglebadge.exclamationmark.fill"
        case .awake: "moon.zzz.fill"
        case .grew: "chart.line.uptrend.xyaxis"
        case .projects: "hammer.fill"
        case .models: "cpu.fill"
        case .installers: "shippingbox.fill"
        case .icloud: "icloud.fill"
        case .snapshots: "camera.fill"
        case .commands: "terminal.fill"
        case .advisor: "bubble.left.and.text.bubble.right.fill"
        case .holding: "tray.full.fill"
        case .history: "list.bullet.clipboard.fill"
        case .clean: "wand.and.stars"
        case .uninstall: "xmark.bin.fill"
        case .duplicates: "doc.on.doc.fill"
        case .old: "clock.fill"
        case .security: "checkmark.shield.fill"
        case .activity: "waveform.path.ecg"
        case .memory: "memorychip.fill"
        }
    }
}

struct Message: Identifiable {
    let id = UUID()
    let title: String
    let text: String
}

@MainActor
final class Model: ObservableObject {
    let rules = Rulebook()
    lazy var cleaner = Cleaner(rules: rules)

    @Published var pane: Pane = .overview {
        didSet {
            category = nil
            // Several screens share one set of ticks; a tick must never carry over to another screen.
            if pane != oldValue { tools.extraTicks = []; tools.fileTicks = [] }
        }
    }
    /// The category opened from the overview.
    @Published var category: StorageCore.Category?
    @Published var wholeDisk = true
    @Published var scanning = false
    /// True while items are being moved or deleted.
    @Published var working = false
    @Published var progress = ""
    @Published var result: ScanResult?
    @Published var analysis = Analysis()
    @Published var volume = VolumeInfo()
    @Published var current: Node?
    @Published var hovered: Node?
    @Published var hoveredOther: Segment?
    @Published var selected: [ObjectIdentifier: Node] = [:]
    @Published var held: [HeldItem] = []
    @Published var confirmMove = false
    @Published var confirmPurge: [HeldItem] = []
    @Published var message: Message?

    /// Folders left out of scans. Cloud folders are left out until the user turns them on.
    @Published var excluded: [String] = UserDefaults.standard.stringArray(forKey: "excluded") ?? Exclusions.cloudDefaults() {
        didSet {
            UserDefaults.standard.set(excluded, forKey: "excluded")
            cleaner.excluded = Exclusions(excluded)
            selected = [:]
        }
    }
    @Published var scannedExclusions: [String] = []
    /// When the shown scan was made, and whether it was loaded from disk.
    @Published var scanDate: Date?
    @Published var restored = false
    var scans: ScanStore { ScanStore(folder: cleaner.holding.deletingLastPathComponent()) }
    /// Everything the user has ever listed, so an included folder stays visible in the list.
    @Published var listed: [String] = UserDefaults.standard.stringArray(forKey: "listed") ?? [] {
        didSet { UserDefaults.standard.set(listed, forKey: "listed") }
    }

    @Published var advice = AdviceStore()
    @Published var report: DiskReport?
    @Published var diagnosis: Diagnosis?
    @Published var macQuestion = ""
    @Published var preparing = false
    @Published var pending: PendingRequest?
    @Published var asking = false
    /// Paths of the latest answer, shown first.
    @Published var answered: [String] = []
    @Published var claudeModel = UserDefaults.standard.string(forKey: "claudeModel") ?? "sonnet" {
        didSet { UserDefaults.standard.set(claudeModel, forKey: "claudeModel") }
    }
    @Published var claudePath = UserDefaults.standard.string(forKey: "claudePath") ?? ClaudeClient.findExecutable() {
        didSet { UserDefaults.standard.set(claudePath, forKey: "claudePath") }
    }
    var advisorTask: Task<Void, Never>?
    var answeredPaths: [String] {
        let rest = advice.entries.sorted { $0.value.date > $1.value.date }.map { $0.key }.filter { !answered.contains($0) }
        return answered.filter { advice[$0] != nil } + rest
    }

    lazy var tools = Tools(model: self)

    private var task: Task<Void, Never>?

    var folderChoices: [String] {
        let home = NSHomeDirectory()
        let top = ((try? FileManager.default.contentsOfDirectory(atPath: home)) ?? []).map { home + "/" + $0 }.filter {
            (try? FileManager.default.attributesOfItem(atPath: $0)[.type] as? FileAttributeType) == .typeDirectory
        }
        return Set(top + Exclusions.cloudDefaults() + listed + excluded)
            .sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
    }

    func setIncluded(_ path: String, _ include: Bool) {
        let path = Rulebook.logical(path)
        if !listed.contains(path) { listed.append(path) }
        if include { excluded.removeAll { $0 == path } }
        else if !excluded.contains(path) { excluded.append(path) }
    }

    func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = true
        panel.showsHiddenFiles = true
        panel.prompt = "Exclude"
        if panel.runModal() == .OK { panel.urls.forEach { setIncluded($0.path, false) } }
    }

    var selectedNodes: [Node] { selected.values.sorted { $0.size > $1.size } }
    var selectedSize: Int64 { selected.values.reduce(0) { $0 + $1.size } }

    static let checkUpdatesKey = "checkUpdates"
    @Published var update: Updates.Result?
    @Published var checkingUpdate = false

    /// Contacts GitHub through git. Automatic checks happen at most once a day and stay quiet unless there is news.
    func checkForUpdates(manual: Bool) {
        let defaults = UserDefaults.standard
        guard let build = Updates.buildInfo(Bundle.main.infoDictionary) else {
            if manual { message = Message(title: "Cannot check for updates", text: "This copy was not built with ./build.sh from a git checkout.") }
            return
        }
        if !manual {
            guard defaults.object(forKey: Model.checkUpdatesKey) as? Bool ?? true else { return }
            if let last = defaults.object(forKey: "lastUpdateCheck") as? Date, Date().timeIntervalSince(last) < 86_400 { return }
        }
        checkingUpdate = true
        Task {
            let result = await Task.detached { Updates.check(source: build.source, commit: build.commit) }.value
            checkingUpdate = false
            defaults.set(Date(), forKey: "lastUpdateCheck")
            update = result
            guard manual else { return }
            switch result {
            case .upToDate: message = Message(title: "StorageLens is up to date", text: "You have the newest version.")
            case .failed(let why): message = Message(title: "Could not check for updates", text: why)
            case .available: showUpdate()
            }
        }
    }

    func showUpdate() {
        guard case .available(let titles)? = update, let build = Updates.buildInfo(Bundle.main.infoDictionary) else { return }
        let command = Updates.command(source: build.source)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(command, forType: .string)
        message = Message(title: "A new version is available",
                          text: "Changes:\n" + titles.prefix(15).map { "• " + $0 }.joined(separator: "\n")
                              + "\n\nTo update, quit StorageLens and run this in Terminal (it is already copied):\n\n" + command)
    }

    /// The page of the setup guide being shown, or nil.
    @Published var setupPage: Int?

    func start() {
        if !UserDefaults.standard.bool(forKey: SetupGuide.doneKey) { setupPage = 0 }
        checkForUpdates(manual: false)
        cleaner.excluded = Exclusions(excluded)
        held = cleaner.held()
        volume = VolumeInfo.current()
        loadLastScan()
    }

    private func loadLastScan() {
        guard result == nil, !scanning else { return }
        let store = scans, rules = rules
        Task {
            let loaded = await Task.detached { store.load().map { ($0, Analysis(root: $0.result.root, rules: rules)) } }.value
            guard let (saved, analysis) = loaded, result == nil, !scanning else { return }
            result = saved.result
            self.analysis = analysis
            current = saved.result.root
            scannedExclusions = saved.excluded
            scanDate = saved.date
            restored = true
            wholeDisk = saved.result.root.name == "/System/Volumes/Data"
        }
    }

    func scan() {
        task?.cancel()
        scanning = true
        progress = "Starting…"
        selected = [:]
        let path = wholeDisk ? "/System/Volumes/Data" : NSHomeDirectory()
        let rules = rules
        let excludedNow = excluded
        let store = scans
        task = Task.detached(priority: .userInitiated) { [weak self] in
            let result = Scanner.scan(path, excluding: Exclusions(excludedNow), progress: { count, file in
                Task { @MainActor in self?.progress = "\(count.formatted()) files — \(Rulebook.logical(file))" }
            }, cancelled: { Task.isCancelled })
            let analysis = result.map { Analysis(root: $0.root, rules: rules) }
            // Saved before the user can change the tree by moving things.
            if let result, !Task.isCancelled { try? store.save(result, excluded: excludedNow) }
            let volume = VolumeInfo.current()
            await MainActor.run {
                guard let self, !Task.isCancelled else { return }
                self.scanning = false
                self.volume = volume
                if let result, let analysis {
                    self.scannedExclusions = excludedNow
                    self.result = result
                    self.analysis = analysis
                    self.current = result.root
                    self.hovered = nil
                    self.scanDate = Date()
                    self.restored = false
                }
            }
        }
    }

    func cancelScan() {
        task?.cancel()
        scanning = false
    }

    func toggle(_ node: Node) {
        if selected[node.id] != nil { selected[node.id] = nil; return }
        if let reason = rules.blockReason(for: node.path) {
            message = Message(title: "Can’t select “\(node.name)”", text: reason)
            return
        }
        // Never keep both a folder and something inside it, so sizes are not counted twice.
        for (id, other) in selected where isInside(other, node) || isInside(node, other) { selected[id] = nil }
        selected[node.id] = node
    }

    private func isInside(_ a: Node, _ b: Node) -> Bool {
        var p = a.parent
        while let n = p { if n === b { return true }; p = n.parent }
        return false
    }

    func moveSelected() {
        let running = Set(NSWorkspace.shared.runningApplications.flatMap {
            [$0.bundleIdentifier, $0.localizedName].compactMap { $0 }
        })
        let nodes = selectedNodes
        let items = nodes.map { ($0.path, $0.size) }
        let cleaner = cleaner
        selected = [:]
        working = true
        let source = "Selection bar, \(pane.rawValue)"
        Task {
            let errors: [String?] = await Task.detached {
                items.map { path, size in
                    do { try cleaner.hold(path, size: size, running: running, source: source); return nil }
                    catch { return "\((path as NSString).lastPathComponent): \(error.localizedDescription)" }
                }
            }.value
            var moved: Int64 = 0
            for (node, error) in zip(nodes, errors) where error == nil {
                moved += node.size
                remove(node)
            }
            let failures = errors.compactMap { $0 }
            held = cleaner.held()
            if let root = result?.root { analysis = Analysis(root: root, rules: rules) }
            var text = "\(formatBytes(moved)) moved to Holding. Space is freed only when you delete it there."
            if !failures.isEmpty { text += "\n\nNot moved:\n" + failures.joined(separator: "\n") }
            working = false
            message = Message(title: "Done", text: text)
        }
    }

    /// Takes a moved item out of the tree without rescanning.
    private func remove(_ node: Node) {
        var p = node.parent
        while let n = p { n.size -= node.size; p = n.parent }
        node.parent?.children.removeAll { $0 === node }
        var c = current
        while let n = c { if n === node { current = node.parent; break }; c = n.parent }
        hovered = nil
    }

    func restore(_ item: HeldItem) {
        do {
            try cleaner.restore(item, source: "Restore button, Holding")
            message = Message(title: "Restored", text: "\(item.originalPath)\n\nScan again to see it.")
        } catch {
            message = Message(title: "Not restored", text: error.localizedDescription)
        }
        held = cleaner.held()
    }

    func purge(_ items: [HeldItem], source: String) {
        let cleaner = cleaner
        working = true
        Task {
            let failures: [String] = await Task.detached {
                items.compactMap { item in
                    do { try cleaner.purge(item, source: source); return nil } catch { return error.localizedDescription }
                }
            }.value
            held = cleaner.held()
            volume = VolumeInfo.current()
            working = false
            if !failures.isEmpty { message = Message(title: "Could not delete everything", text: failures.joined(separator: "\n")) }
        }
    }

    func reveal(_ path: String) {
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: Rulebook.logical(path))])
    }
}
