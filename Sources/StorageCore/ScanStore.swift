import Foundation

/// Keeps the latest scan for the next start, and small summaries of earlier ones to compare.
public struct ScanStore {
    public static let summaryMinimum: Int64 = 100 * 1024 * 1024
    public static let keepSummaries = 30

    public struct Summary: Codable, Identifiable {
        public var date: Date
        public let root: String
        public let excluded: [String]
        public let total: Int64
        /// Folders and files of at least `summaryMinimum`.
        public let sizes: [String: Int64]
        public var id: Date { date }
        public func comparable(with other: Summary) -> Bool {
            root == other.root && Set(excluded) == Set(other.excluded)
        }
    }

    public struct Change: Identifiable {
        public let path: String
        public let before: Int64?
        public let after: Int64?
        /// A missing side means "under the summary minimum", counted as zero.
        public var delta: Int64 { (after ?? 0) - (before ?? 0) }
        public var id: String { path }
    }

    private struct Item: Codable {
        let n: String, d: Bool, p: Int, s: Int64, l: Int64, m: Date?
    }
    private struct Saved: Codable {
        let date: Date, excluded: [String], inaccessible: [String], files: Int, items: [Item]
    }

    public let folder: URL
    public init(folder: URL) { self.folder = folder }

    private var latest: URL { folder.appendingPathComponent("last-scan.json") }
    private var summariesFile: URL { folder.appendingPathComponent("scan-summaries.json") }

    public func save(_ result: ScanResult, excluded: [String], date: Date = Date()) throws {
        var items: [Item] = []
        var sizes: [String: Int64] = [:]
        func add(_ node: Node, parent: Int, path: String) {
            let index = items.count
            items.append(Item(n: node.name, d: node.isDirectory, p: parent, s: node.size, l: node.looseSize, m: node.modified))
            if node.size >= ScanStore.summaryMinimum { sizes[Rulebook.logical(path)] = node.size }
            for child in node.children {
                add(child, parent: index, path: (path as NSString).appendingPathComponent(child.name))
            }
        }
        add(result.root, parent: -1, path: result.root.name)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let saved = Saved(date: date, excluded: excluded, inaccessible: result.inaccessible, files: result.fileCount, items: items)
        try JSONEncoder().encode(saved).write(to: latest, options: .atomic)
        let summary = Summary(date: date, root: result.root.name, excluded: excluded, total: result.root.size, sizes: sizes)
        let all = Array((summaries() + [summary]).suffix(ScanStore.keepSummaries))
        try JSONEncoder().encode(all).write(to: summariesFile, options: .atomic)
    }

    public func load() -> (result: ScanResult, date: Date, excluded: [String])? {
        guard let data = try? Data(contentsOf: latest),
              let saved = try? JSONDecoder().decode(Saved.self, from: data), !saved.items.isEmpty else { return nil }
        var nodes: [Node] = []
        for item in saved.items {
            // Parents always come before their children.
            guard item.p < nodes.count, (item.p >= 0) != nodes.isEmpty else { return nil }
            let parent = item.p >= 0 ? nodes[item.p] : nil
            let node = Node(name: item.n, isDirectory: item.d, parent: parent)
            node.size = item.s
            node.looseSize = item.l
            node.modified = item.m
            parent?.children.append(node)
            nodes.append(node)
        }
        return (ScanResult(root: nodes[0], inaccessible: saved.inaccessible, fileCount: saved.files), saved.date, saved.excluded)
    }

    /// Oldest first.
    public func summaries() -> [Summary] {
        guard let data = try? Data(contentsOf: summariesFile) else { return [] }
        return (try? JSONDecoder().decode([Summary].self, from: data)) ?? []
    }

    /// Biggest changes first. A folder is left out when one thing inside it explains nearly all of its change.
    public static func changes(from old: Summary, to new: Summary, minimum: Int64 = summaryMinimum) -> [Change] {
        let all = Set(old.sizes.keys).union(new.sizes.keys)
            .map { Change(path: $0, before: old.sizes[$0], after: new.sizes[$0]) }
            .filter { abs($0.delta) >= minimum }
        var explained = Set<String>()
        let byPath = Dictionary(uniqueKeysWithValues: all.map { ($0.path, $0.delta) })
        for change in all {
            var parent = (change.path as NSString).deletingLastPathComponent
            while parent.count > 1 {
                if let d = byPath[parent], (d > 0) == (change.delta > 0), abs(change.delta) * 10 >= abs(d) * 9 {
                    explained.insert(parent)
                }
                parent = (parent as NSString).deletingLastPathComponent
            }
        }
        return all.filter { !explained.contains($0.path) && $0.path != "/" && $0.path != new.root }
            .sorted { abs($0.delta) > abs($1.delta) }
    }
}
