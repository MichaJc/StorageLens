import Foundation

public struct Finding: Identifiable {
    public let node: Node
    public let verdict: Verdict
    public var id: ObjectIdentifier { node.id }
}

public struct Analysis {
    public var categories: [(Category, Int64)] = []
    public var findings: [Finding] = []
    public var largeFiles: [Finding] = []
    /// Large items worth asking about: unknown ones first, then those needing judgement.
    public var reviewCandidates: [Node] = []
    /// What each category is made of, largest first.
    public var items: [Category: [Node]] = [:]

    public init() {}

    public init(root: Node, rules: Rulebook) {
        var totals: [Category: Int64] = [:]
        var files: [Finding] = []
        var found: [Finding] = []
        // Folders that hold more than one category.
        var mixed = Set<ObjectIdentifier>()
        @discardableResult
        func walk(_ node: Node, covered: Bool) -> Category {
            let path = node.path
            let v = rules.verdict(for: path)
            var covered = covered
            // Suggest the outermost removable item only, so suggestions never overlap.
            if !covered, v.safety == .safe || v.safety == .caution, v.category != .personal || !node.isDirectory,
               node.size >= 50_000_000, rules.blockReason(for: path) == nil {
                found.append(Finding(node: node, verdict: v))
                covered = true
            }
            if node.isDirectory {
                totals[v.category, default: 0] += node.looseSize
                for child in node.children {
                    if walk(child, covered: covered) != v.category || mixed.contains(child.id) { mixed.insert(node.id) }
                }
            } else {
                totals[v.category, default: 0] += node.size
                files.append(Finding(node: node, verdict: v))
            }
            return v.category
        }
        walk(root, covered: false)

        // List each category by its outermost items that can be dealt with as a whole.
        var grouped: [Category: [Node]] = [:]
        func list(_ node: Node) {
            guard node.size >= 10_000_000 else { return }
            // An app is always one item, never its insides.
            if node.name.hasSuffix(".app") {
                grouped[rules.verdict(for: node.path).category, default: []].append(node); return
            }
            if !mixed.contains(node.id) {
                let v = rules.verdict(for: node.path)
                let whole = node.children.isEmpty || v.safety == .never
                    || rules.blockReason(for: node.path) == nil
                if whole { grouped[v.category, default: []].append(node); return }
            }
            node.children.forEach(list)
        }
        list(root)
        items = grouped.mapValues { Array($0.sorted { $0.size > $1.size }.prefix(300)) }
        var unknown: [Node] = []
        func search(_ node: Node) {
            // Folders below 500 MB cannot hold a candidate, so they are not even classified.
            guard node.size >= 500_000_000 else { return }
            if rules.verdict(for: node.path).safety == .unknown {
                // Go deeper while one child explains most of the folder.
                if let big = node.children.first(where: { $0.size > node.size / 10 * 8 }) { search(big); return }
                if rules.blockReason(for: node.path) == nil { unknown.append(node); return }
            }
            node.children.forEach(search)
        }
        search(root)
        reviewCandidates = Array((unknown.sorted { $0.size > $1.size }
            + found.filter { $0.verdict.safety == .caution }.map { $0.node }.sorted { $0.size > $1.size }).prefix(50))
        categories = totals.sorted { $0.value > $1.value }.map { ($0.key, $0.value) }
        findings = found.sorted { $0.node.size > $1.node.size }
        largeFiles = Array(files.sorted { $0.node.size > $1.node.size }.prefix(200))
    }
}

public struct VolumeInfo {
    public var total: Int64 = 0
    public var free: Int64 = 0
    public var purgeable: Int64 = 0
    public var swap: Int64 = 0
    public var snapshots: [String] = []
    /// Only the swap files; `swap` also includes the sleep image, which a restart does not remove.
    public var swapFiles: Int64 = 0
    public var uptime: TimeInterval = 0

    /// Why a restart is worth it right now, or nil.
    public var restartAdvice: String? {
        let days = Int(uptime / 86_400)
        let lowSpace = total > 0 && free < total / 10
        let large = swapFiles >= 4_000_000_000
        let stale = days >= 7 && swapFiles >= 1_000_000_000
        let tight = lowSpace && swapFiles >= 2_000_000_000
        guard large || stale || tight else { return nil }
        var text = "Swap files take \(formatBytes(swapFiles)) and your Mac was last started \(days == 0 ? "less than a day" : "\(days) day(s)") ago."
        if lowSpace { text += " Free space is also low." }
        return text + " A restart usually gives most of this back. Save your work first."
    }

    public init() {}

    public static func current() -> VolumeInfo {
        var info = VolumeInfo()
        let url = URL(fileURLWithPath: NSHomeDirectory())
        if let v = try? url.resourceValues(forKeys: [.volumeTotalCapacityKey, .volumeAvailableCapacityKey,
                                                     .volumeAvailableCapacityForImportantUsageKey]) {
            info.total = Int64(v.volumeTotalCapacity ?? 0)
            info.free = Int64(v.volumeAvailableCapacity ?? 0)
            info.purgeable = max(0, (v.volumeAvailableCapacityForImportantUsage ?? 0) - info.free)
        }
        let vm = "/System/Volumes/VM"
        for name in (try? FileManager.default.contentsOfDirectory(atPath: vm)) ?? [] {
            var st = stat()
            if lstat(vm + "/" + name, &st) == 0 {
                let size = Int64(st.st_blocks) * 512
                info.swap += size
                if name.hasPrefix("swapfile") { info.swapFiles += size }
            }
        }
        var boot = timeval()
        var length = MemoryLayout<timeval>.size
        if sysctlbyname("kern.boottime", &boot, &length, nil, 0) == 0 {
            info.uptime = Date().timeIntervalSince1970 - TimeInterval(boot.tv_sec)
        }
        // Listing only; StorageLens never deletes snapshots.
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/tmutil")
        process.arguments = ["listlocalsnapshots", "/"]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        if (try? process.run()) != nil {
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            info.snapshots = String(decoding: data, as: UTF8.self).split(separator: "\n")
                .map(String.init).filter { $0.hasPrefix("com.apple.") }
        }
        return info
    }
}

public func formatBytes(_ bytes: Int64) -> String {
    ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
}
