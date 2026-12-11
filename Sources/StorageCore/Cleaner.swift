import Foundation

public struct HeldItem: Codable, Identifiable {
    public let id: UUID
    public let originalPath: String
    public let size: Int64
    public let date: Date
}

public struct CleanError: LocalizedError {
    public let errorDescription: String?
    init(_ message: String) { errorDescription = message }
}

/// Moves items into a holding folder. Nothing is deleted except by an explicit `purge`.
public struct Cleaner {
    public let rules: Rulebook
    public let holding: URL

    public var excluded = Exclusions()
    public var history: History { History(url: holding.deletingLastPathComponent().appendingPathComponent("history.jsonl")) }

    /// Runs an action and records it, whether it worked or not.
    func recorded<T>(_ action: HistoryEntry.Action, _ path: String, size: Int64, source: String, _ work: () throws -> T) throws -> T {
        do {
            let value = try work()
            history.add(action, path, size: size, source: source)
            return value
        } catch {
            history.add(action, path, size: size, source: source, failure: error.localizedDescription)
            throw error
        }
    }

    public init(rules: Rulebook = Rulebook(), holding: URL? = nil) {
        self.rules = rules
        self.holding = holding ?? URL(fileURLWithPath: rules.home + "/Library/Application Support/StorageLens/Holding")
    }

    private func entry(_ id: UUID) -> URL { holding.appendingPathComponent(id.uuidString) }
    private func manifest(_ id: UUID) -> URL { entry(id).appendingPathComponent("manifest.json") }

    private static func exists(_ path: String) -> Bool {
        var st = stat()
        return lstat(path, &st) == 0
    }

    /// Throws if the item must not be moved. `running` holds names and bundle IDs of running apps.
    public func check(_ rawPath: String, running: Set<String> = []) throws {
        let path = Rulebook.logical(rawPath)
        if let reason = rules.blockReason(for: path) { throw CleanError(reason) }
        if excluded.overlaps(path) { throw CleanError("It is, or contains, a folder you excluded.") }
        guard Cleaner.exists(path) else { throw CleanError("It no longer exists.") }

        // A symlinked parent folder could point somewhere protected.
        let parent = (path as NSString).deletingLastPathComponent
        guard let resolved = realpath(parent, nil) else { throw CleanError("Cannot resolve the parent folder.") }
        defer { free(resolved) }
        guard Rulebook.logical(String(cString: resolved)).lowercased() == parent.lowercased() else {
            throw CleanError("A parent folder is a link to another place.")
        }

        let owners = Set(running.map { $0.lowercased() })
        let parts = path.dropFirst(rules.home.count).split(separator: "/").map { $0.lowercased() }
        if parts.first == "library", parts.count > 2, owners.contains(parts[2]) {
            throw CleanError("The app that owns it is running. Quit it first.")
        }

        let lower = path.lowercased()
        if lower.contains("/.lmstudio/models/") || lower.contains("/.cache/lm-studio/"), owners.contains("lm studio") {
            throw CleanError("LM Studio is running. Quit it first.")
        }

        // Look at everything inside, so protected data nested anywhere blocks the whole item.
        guard let cPath = strdup(path) else { throw CleanError("Out of memory.") }
        defer { free(cPath) }
        var argv: [UnsafeMutablePointer<CChar>?] = [cPath, nil]
        guard let stream = fts_open(&argv, FTS_PHYSICAL | FTS_NOCHDIR, nil) else { throw CleanError("Cannot inspect it.") }
        defer { fts_close(stream) }
        let device = { () -> Int32 in var st = stat(); lstat(path, &st); return st.st_dev }()
        while let e = fts_read(stream) {
            let info = Int32(e.pointee.fts_info)
            let item = String(cString: e.pointee.fts_path)
            if info == FTS_DNR || info == FTS_ERR || info == FTS_NS { throw CleanError("Part of it cannot be read: \(item)") }
            if let st = e.pointee.fts_statp, st.pointee.st_dev != device { throw CleanError("It contains another volume: \(item)") }
            if info != FTS_DP, rules.verdict(for: item).safety == .never {
                throw CleanError("Contains protected data: \(item)")
            }
        }
    }

    @discardableResult
    public func hold(_ rawPath: String, size: Int64, running: Set<String> = [], source: String) throws -> HeldItem {
        try recorded(.moved, Rulebook.logical(rawPath), size: size, source: source) {
            try check(rawPath, running: running)
            return try move(Rulebook.logical(rawPath), size: size)
        }
    }

    /// Callers must have checked the path.
    func move(_ path: String, size: Int64) throws -> HeldItem {
        let item = HeldItem(id: UUID(), originalPath: path, size: size, date: Date())
        let dir = entry(item.id)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        do {
            // Manifest first, so a moved item is never left without a record.
            try JSONEncoder().encode(item).write(to: manifest(item.id), options: .atomic)
            let target = dir.appendingPathComponent("item").path
            guard rename(path, target) == 0 else { throw CleanError("Could not move it: \(String(cString: strerror(errno)))") }
        } catch {
            try? FileManager.default.removeItem(at: manifest(item.id))
            rmdir(dir.path)
            throw error
        }
        return item
    }

    public func held() -> [HeldItem] {
        let ids = (try? FileManager.default.contentsOfDirectory(atPath: holding.path)) ?? []
        return ids.compactMap { UUID(uuidString: $0) }
            .compactMap { try? JSONDecoder().decode(HeldItem.self, from: Data(contentsOf: manifest($0))) }
            .sorted { $0.date > $1.date }
    }

    public func restore(_ item: HeldItem, source: String) throws {
        try recorded(.restored, item.originalPath, size: item.size, source: source) { try putBack(item) }
    }

    private func putBack(_ item: HeldItem) throws {
        let source = entry(item.id).appendingPathComponent("item").path
        guard !Cleaner.exists(item.originalPath) else {
            throw CleanError("Something new exists at \(item.originalPath). Move it away first.")
        }
        try FileManager.default.createDirectory(atPath: (item.originalPath as NSString).deletingLastPathComponent,
                                                withIntermediateDirectories: true)
        guard rename(source, item.originalPath) == 0 else {
            throw CleanError("Could not restore: \(String(cString: strerror(errno)))")
        }
        try FileManager.default.removeItem(at: entry(item.id))
    }

    /// Permanent. Only call after the user has confirmed.
    public func purge(_ item: HeldItem, source: String) throws {
        try recorded(.deleted, item.originalPath, size: item.size, source: source) { try erase(item) }
    }

    private func erase(_ item: HeldItem) throws {
        // The data goes first: if this fails halfway, the manifest stays and the item remains listed.
        let data = entry(item.id).appendingPathComponent("item")
        if Cleaner.exists(data.path) { try FileManager.default.removeItem(at: data) }
        try FileManager.default.removeItem(at: entry(item.id))
    }
}
