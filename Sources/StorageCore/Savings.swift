import Foundation

/// Everything the finders could free, on one page. Only looks; each source is handled in its own tool.
public enum Savings {
    public struct Source: Identifiable {
        public enum Ease: Int, Comparable {
            case easy, check, careful
            public static func < (a: Ease, b: Ease) -> Bool { a.rawValue < b.rawValue }
        }
        /// Which tool deals with it. The app maps this to a screen.
        public enum Tool: String { case holding, trash, safeClean, installers, captures, projects, models, hidden }
        public let tool: Tool
        public let title: String
        public let bytes: Int64
        public let count: Int
        public let ease: Ease
        public let note: String
        public var id: String { tool.rawValue }
        public init(tool: Tool, title: String, bytes: Int64, count: Int, ease: Ease, note: String) {
            self.tool = tool
            self.title = title
            self.bytes = bytes
            self.count = count
            self.ease = ease
            self.note = note
        }
    }

    /// Easy ones first, then by size. Empty sources are left out.
    public static func rank(_ sources: [Source]) -> [Source] {
        sources.filter { $0.bytes > 0 }.sorted { ($0.ease, -$0.bytes) < ($1.ease, -$1.bytes) }
    }

    public static func find(held: [HeldItem], rules: Rulebook, running: Set<String>, excluded: Exclusions,
                            cancelled: () -> Bool = { false }) -> [Source] {
        func total(_ sizes: [Int64]) -> Int64 { sizes.reduce(0, +) }
        let home = rules.home
        var sources: [Source] = [
            Source(tool: .holding, title: "Already in Holding", bytes: total(held.map { $0.size }), count: held.count, ease: .easy,
                   note: "You moved these before. Deleting them there frees the space for good."),
        ]
        // An unreadable Trash gives an empty list and is simply left out.
        let trash = (try? FileManager.default.contentsOfDirectory(atPath: home + "/.Trash"))?.filter { $0 != ".DS_Store" } ?? []
        sources.append(Source(tool: .trash, title: "Trash", bytes: total(trash.map { ModelStore.measure(home + "/.Trash/" + $0).size }),
                              count: trash.count, ease: .easy, note: "Look through it, then empty it in Finder."))
        let safe = SafeClean.find(rules: rules, running: running, excluded: excluded)
        sources.append(Source(tool: .safeClean, title: "Caches and logs that rebuild themselves", bytes: total(safe.map { $0.size }),
                              count: safe.count, ease: .easy, note: "Move to Holding, then delete."))
        if cancelled() { return [] }
        let installers = Installers.find(home: home, excluded: excluded, cancelled: cancelled)
        sources.append(Source(tool: .installers, title: "Installer files and unpacked archives", bytes: total(installers.map { $0.size }),
                              count: installers.count, ease: .check, note: "Check you can download them again."))
        let captures = ScreenCaptures.find(home: home, excluded: excluded, cancelled: cancelled)
        sources.append(Source(tool: .captures, title: "Screenshots and screen recordings", bytes: total(captures.map { $0.size }),
                              count: captures.count, ease: .check, note: "Keep the ones you still need."))
        let projects = Projects.find(home: home, olderThanMonths: 6, excluded: excluded, cancelled: cancelled)
        sources.append(Source(tool: .projects, title: "Build folders of projects untouched for 6 months", bytes: total(projects.map { $0.size }),
                              count: projects.count, ease: .check, note: "Rebuilt or reinstalled when you return to the project."))
        if cancelled() { return [] }
        let models = ModelStore.all(home: home)
        sources.append(Source(tool: .models, title: "Local AI models", bytes: total(models.map { $0.frees }),
                              count: models.count, ease: .careful, note: "Only the ones you no longer use. Downloading again is slow."))
        let hidden = Hogs.find(home: home, cancelled: cancelled)
        // Photos, backups and messages are personal data, not something to count as savings.
        let rows = hidden.first?.rows.filter { row in row.path != nil && !Hogs.isPersonal(row.title) } ?? []
        sources.append(Source(tool: .hidden, title: "Large items hidden in apps and tools",
                              bytes: total(rows.compactMap { $0.path }.map { ModelStore.measure($0).size }),
                              count: rows.count, ease: .careful,
                              note: "Virtual machines, caches and tools (not photos, mail or backups). Each needs its own app; much you may want to keep."))
        return rank(sources)
    }
}

/// When the disk would be full if it kept filling as between saved scans.
public enum Forecast {
    public struct Result: Equatable {
        public let bytesPerDay: Double
        /// nil when the disk is not filling up.
        public let daysLeft: Int?
        public init(bytesPerDay: Double, daysLeft: Int?) {
            self.bytesPerDay = bytesPerDay
            self.daysLeft = daysLeft
        }
    }

    /// Needs three or more points covering at least two days; fewer say nothing about a trend.
    public static func of(points: [(date: Date, used: Int64)], free: Int64) -> Result? {
        guard points.count >= 3, let first = points.map({ $0.date }).min(), let last = points.map({ $0.date }).max(),
              last.timeIntervalSince(first) >= 2 * 86_400 else { return nil }
        let xs = points.map { $0.date.timeIntervalSince(first) / 86_400 }, ys = points.map { Double($0.used) }
        let mx = xs.reduce(0, +) / Double(xs.count), my = ys.reduce(0, +) / Double(ys.count)
        let spread = xs.reduce(0) { $0 + ($1 - mx) * ($1 - mx) }
        let slope = zip(xs, ys).reduce(0) { $0 + ($1.0 - mx) * ($1.1 - my) } / spread
        let days = slope > 50_000_000 ? Int(Double(free) / slope) : nil   // under 50 MB a day is noise
        return Result(bytesPerDay: slope, daysLeft: days)
    }
}

/// What developer tools themselves say they could free. Preview commands only.
public enum DeveloperTools {
    public static func check(find: (String) -> String? = Command.find) -> [InsightSection] {
        var sections: [InsightSection] = []
        func section(_ title: String, _ output: String?, missing: String) {
            let lines = (output ?? "").split(separator: "\n").map(String.init).filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
            sections.append(InsightSection(title, lines.isEmpty
                ? [Insight(output == nil ? missing : "Nothing to report", status: output == nil ? .unknown : .good)]
                : lines.suffix(15).map { Insight($0) }))
        }
        if let docker = find("docker") {
            section("Docker (docker system df)", Probe.read(docker, ["system", "df"]), missing: "Docker is not running.")
        }
        if let brew = find("brew") {
            section("Homebrew preview (brew cleanup -n)",
                    Probe.read(brew, ["cleanup", "-n"], timeout: 90,
                               environment: ["HOMEBREW_NO_AUTO_UPDATE": "1", "HOMEBREW_NO_ANALYTICS": "1", "HOMEBREW_NO_ENV_HINTS": "1"]),
                    missing: "Homebrew did not answer.")
            // Compares with the package list already downloaded; nothing is fetched or upgraded.
            let outdated = Probe.read(brew, ["outdated", "--verbose"], timeout: 90,
                                      environment: ["HOMEBREW_NO_AUTO_UPDATE": "1", "HOMEBREW_NO_ANALYTICS": "1", "HOMEBREW_NO_ENV_HINTS": "1"])
            let count = outdated?.split(separator: "\n").count
            sections.append(InsightSection("Homebrew packages with newer versions", [
                Insight(count.map { "\($0) package(s)" } ?? "Homebrew did not answer.",
                        note: "For information. Upgrading can change how your tools behave; `brew outdated` lists them.",
                        status: count == nil ? .unknown : .info)]))
        }
        return sections.isEmpty ? [InsightSection("Developer tools", [Insight("Neither Docker nor Homebrew found")])] : sections
    }
}
