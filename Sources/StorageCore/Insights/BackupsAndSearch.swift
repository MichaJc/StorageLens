import Foundation

/// Large things Time Machine backs up that can be downloaded or rebuilt. Only asks; adds no exclusions.
public enum BackupBloat {
    static let candidates: [(title: String, path: String, why: String)] = [
        ("Ollama models", ".ollama/models", "Can usually be downloaded again."),
        ("LM Studio models", ".lmstudio/models", "Can usually be downloaded again."),
        ("Hugging Face downloads", ".cache/huggingface", "Can usually be downloaded again."),
        ("Parallels virtual machines", "Parallels", "Every change inside can make Time Machine copy large files again. Exclude only if the contents are safe elsewhere."),
        ("Conda environments", "miniconda3", "Can be recreated if you have the environment files."),
        ("npm cache", ".npm", "A download cache."),
        ("Xcode build output", "Library/Developer/Xcode/DerivedData", "Rebuilt by Xcode."),
        ("Simulators", "Library/Developer/CoreSimulator", "Recreated by Xcode."),
        ("Docker data", "Library/Containers/com.docker.docker", "Images can be pulled again; volumes may hold your data."),
        ("Steam games", "Library/Application Support/Steam", "Can be downloaded again; check saved games."),
    ]

    /// Reads `tmutil isexcluded` output: true = excluded, nil = unknown.
    public static func excluded(_ output: String?) -> Bool? {
        guard let line = output?.trimmingCharacters(in: .whitespaces) else { return nil }
        return line.hasPrefix("[Excluded]") ? true : line.hasPrefix("[Included]") ? false : nil
    }

    public static func check(home: String = NSHomeDirectory(), cancelled: () -> Bool = { false }) -> [InsightSection] {
        let destinations = Probe.read("/usr/bin/tmutil", ["destinationinfo"], allowFailure: true) ?? ""
        let settings = "x-apple.systempreferences:com.apple.Time-Machine-Settings.extension"
        guard destinations.split(separator: "\n").contains(where: { $0.hasPrefix("Name") }) else {
            return [InsightSection("Time Machine", [Insight("No Time Machine disk is set up", settings: settings)])]
        }
        var included: [(Int64, Insight)] = [], left: [Insight] = []
        for item in candidates {
            if cancelled() { break }
            let path = home + "/" + item.path
            guard FileManager.default.fileExists(atPath: path) else { continue }
            let size = ModelStore.measure(path).size
            guard size >= 500_000_000 else { continue }
            switch excluded(Probe.read("/usr/bin/tmutil", ["isexcluded", path])) {
            case false?:
                included.append((size, Insight(item.title, formatBytes(size), note: item.why, status: .warning, path: path, settings: settings)))
            case true?: left.append(Insight(item.title, formatBytes(size), note: "Already left out.", status: .good, path: path))
            case nil: left.append(Insight(item.title, formatBytes(size), note: "Could not ask Time Machine.", status: .unknown, path: path))
            }
        }
        let rows = included.sorted { $0.0 > $1.0 }.map { $0.1 }
        var sections = [InsightSection("Backed up although it could be fetched or rebuilt (\(formatBytes(included.reduce(0) { $0 + $1.0 })))",
            rows.isEmpty ? [Insight("Nothing large found", status: .good)]
                : rows + [Insight("To leave something out", note: "Time Machine settings > Options > + and pick the folder. Your choice: it will then not be in your backup.", settings: settings)])]
        if !left.isEmpty { sections.append(InsightSection("Other", left)) }
        return sections
    }
}

/// Facts about Spotlight search. Reports only: reindexing or restarting it is for the user to decide.
public enum SpotlightStatus {
    public static func sections(indexing: String?, launched: Bool?, program: String? = nil, shortcut: Insight? = nil, reports: [Crashes.Report]) -> [InsightSection] {
        let text = indexing?.lowercased() ?? ""
        var rows = [text.contains("indexing disabled") ? Insight("Indexing", "Off on at least one volume", status: .warning)
            : text.contains("indexing enabled") ? Insight("Indexing", "On", status: .good)
            : Insight("Indexing", "Unknown", status: .unknown)]
        rows.append(launched.map {
            Insight("Spotlight program", $0 ? program ?? "Running" : "Not running",
                    note: $0 ? "This macOS can run Siri AI in its place. Neither proves that ⌘Space opens search: try it." : "Command-Space needs it. A restart of the Mac is the safe first step.",
                    status: $0 ? .info : .warning)
        } ?? Insight("Spotlight program", "Unknown", status: .unknown))
        if let shortcut { rows.append(shortcut) }
        let spot = reports.filter { $0.app.lowercased().contains("spotlight") || $0.app == "mds" || $0.app == "mds_stores" }
        for (key, list) in Dictionary(grouping: spot, by: { $0.app + " · " + $0.kind.rawValue }).sorted(by: { $0.key < $1.key }) {
            rows.append(Insight(key, "× \(list.count)", note: "In the last 30 days.", status: .info, path: list.first?.path))
        }
        rows.append(Insight("If search does not work", note: "Check Keyboard > Keyboard Shortcuts > Spotlight, and that the Siri shortcut under Apple Intelligence & Siri does not also use ⌘Space. Then restart.",
                            settings: "x-apple.systempreferences:com.apple.Spotlight-Settings.extension"))
        return [InsightSection("Spotlight search", rows)]
    }

    /// macOS 27 can replace the Spotlight program with "Siri AI"; either one counts.
    public static func searchWindowRuns(_ processes: String) -> Bool { searchWindow(processes) != nil }

    public static func searchWindow(_ processes: String) -> String? {
        let lines = processes.split(separator: "\n")
        if lines.contains(where: { $0.hasSuffix("/Spotlight.app/Contents/MacOS/Spotlight") }) { return "Spotlight is running" }
        if lines.contains(where: { $0.hasSuffix("/Siri AI.app/Contents/MacOS/Siri AI") }) { return "Not running; Siri AI is" }
        return nil
    }

    public static func check(home: String = NSHomeDirectory()) -> [InsightSection] {
        let list = Probe.read("/bin/ps", ["-axo", "comm="])
        let launched = list.map(searchWindowRuns)
        let reports = Crashes.read(folders: [home + "/Library/Logs/DiagnosticReports", "/Library/Logs/DiagnosticReports"],
                                   since: Date().addingTimeInterval(-30 * 86_400)).reports
        return sections(indexing: Probe.read("/usr/bin/mdutil", ["-s", "/", "/System/Volumes/Data"], allowFailure: true),
                        launched: launched, program: list.flatMap(searchWindow), shortcut: SearchShortcut.check(), reports: reports)
    }
}
