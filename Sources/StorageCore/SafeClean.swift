import Foundation

/// The one-click list. Much narrower than the "safe" rating: only things that are rebuilt by themselves.
public enum SafeClean {
    public struct Item: Identifiable {
        public let path: String
        public let size: Int64
        public let reason: String
        public var id: String { path }
    }

    /// Caches that can hold offline downloads or other things that are slow or impossible to get back.
    static let keep = ["com.apple.", "cloudkit", "spotify", "tidal", "deezer", "audible", "podcast", "netflix", "storagelens"]

    /// Names of every running process, lowercased. Command line tools do not show up as apps.
    public static func processNames() -> Set<String> {
        var pids = [pid_t](repeating: 0, count: 8192)
        let count = proc_listallpids(&pids, Int32(pids.count * MemoryLayout<pid_t>.size))
        var names = Set<String>()
        var buffer = [CChar](repeating: 0, count: 256)
        for pid in pids.prefix(max(0, Int(count))) where proc_name(pid, &buffer, UInt32(buffer.count)) > 0 {
            names.insert(String(cString: buffer).lowercased())
        }
        return names
    }

    private static func inUse(_ owner: String, _ running: Set<String>) -> Bool {
        let o = owner.lowercased()
        return running.contains { r in
            let r = r.lowercased()
            return r == o || o.hasPrefix(r + ".") || r.hasPrefix(o + ".")
        }
    }

    private static func size(_ path: String) -> Int64 { Scanner.scan(path)?.root.size ?? 0 }

    /// `running` holds names and bundle IDs of running apps and processes. Read-only.
    public static func find(rules: Rulebook, running: Set<String>, excluded: Exclusions = Exclusions()) -> [Item] {
        let home = rules.home, fm = FileManager.default
        var found: [Item] = []
        func add(_ relative: String, _ reason: String, owners: [String]) {
            let path = home + "/" + relative
            var st = stat()
            guard lstat(path, &st) == 0, st.st_mode & S_IFMT == S_IFDIR,
                  !owners.contains(where: { inUse($0, running) }),
                  rules.blockReason(for: path) == nil, !excluded.overlaps(path) else { return }
            let bytes = size(path)
            if bytes >= 1_000_000 { found.append(Item(path: path, size: bytes, reason: reason)) }
        }
        func children(_ relative: String) -> [String] {
            ((try? fm.contentsOfDirectory(atPath: home + "/" + relative)) ?? []).sorted()
        }

        // Only caches named after a bundle ID: otherwise we cannot tell whether the owner is running.
        for name in children("Library/Caches")
        where name.split(separator: ".").count >= 3 && !keep.contains(where: { name.lowercased().contains($0) }) {
            add("Library/Caches/" + name, "App cache, rebuilt by the app", owners: [name])
        }
        for name in children("Library/Logs")
        where !name.lowercased().hasPrefix("com.apple") && name != "DiagnosticReports" {
            add("Library/Logs/" + name, "Log files", owners: [name])
        }
        add("Library/Developer/Xcode/DerivedData", "Xcode build output, rebuilt on the next build", owners: ["Xcode", "xcodebuild"])
        add("Library/Developer/CoreSimulator/Caches", "Simulator cache", owners: ["Simulator", "Xcode"])
        add("Library/Caches/Homebrew", "Homebrew downloads, fetched again if needed", owners: ["brew"])
        add("Library/Caches/pip", "pip downloads, fetched again if needed", owners: ["pip", "pip3"])
        add(".cache/pip", "pip downloads, fetched again if needed", owners: ["pip", "pip3"])
        add(".npm/_cacache", "npm downloads, fetched again if needed", owners: ["npm"])
        return found.sorted { $0.size > $1.size }
    }
}
