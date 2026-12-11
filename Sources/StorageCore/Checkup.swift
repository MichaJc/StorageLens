import Foundation

/// A quick pass over the fast checks, keeping only what deserves attention.
public enum Checkup {
    public enum Area: String { case health, space, crashes, security, search }
    public struct Item: Identifiable {
        public let id = UUID()
        public let area: Area
        public let title: String
        public let value: String
    }

    public static func warnings(_ sections: [InsightSection], area: Area) -> [Item] {
        sections.flatMap { $0.rows }.filter { $0.status == .warning }.map { Item(area: area, title: $0.title, value: $0.value) }
    }

    /// Takes a few seconds. Reads only.
    public static func run(home: String = NSHomeDirectory()) -> [Item] {
        var items = warnings(Health.check(), area: .health)
        // Heavy-use reports are history with nothing to do about them, so only crashes and restarts come here.
        items += warnings(Array(Crashes.check(home: home).prefix(1)), area: .crashes)
        items += warnings(SpotlightStatus.check(home: home), area: .search)
        let odd = SecurityCheck.startupItems().filter { $0.suspicious }
        if !odd.isEmpty { items.append(Item(area: .security, title: "Startup items worth a look", value: "\(odd.count)")) }
        return items
    }
}

/// Large git histories in your projects.
public enum GitRepos {
    public static func find(home: String = NSHomeDirectory(), minimum: Int64 = 200_000_000, excluded: Exclusions = Exclusions(),
                            cancelled: () -> Bool = { false }) -> [InsightSection] {
        let fm = FileManager.default
        var found: [(Int64, String)] = []
        func search(_ folder: String, depth: Int) {
            if cancelled() || depth > 6 { return }
            for name in (try? fm.contentsOfDirectory(atPath: folder)) ?? [] {
                let path = folder + "/" + name
                var st = stat()
                guard lstat(path, &st) == 0, st.st_mode & S_IFMT == S_IFDIR, st.st_flags & 0x4000_0000 == 0,
                      !excluded.contains(path) else { continue }
                if name == ".git" {
                    let size = ModelStore.measure(path).size
                    if size >= minimum { found.append((size, folder)) }
                } else if !name.hasPrefix("."), name != "node_modules", !(depth == 0 && name == "Library"),
                          !FileSearch.packages.contains(where: { name.lowercased().hasSuffix($0) }) {
                    search(path, depth: depth + 1)
                }
            }
        }
        search(home, depth: 0)
        let rows = found.sorted { $0.0 > $1.0 }.map {
            Insight(($0.1 as NSString).lastPathComponent, formatBytes($0.0),
                    note: "History of this project. `git gc` in it can shrink it; never delete .git unless the work is saved elsewhere.", path: $0.1)
        }
        return [InsightSection("Large git histories", rows.isEmpty ? [Insight("None over \(formatBytes(minimum))", status: .good)] : rows)]
    }
}
