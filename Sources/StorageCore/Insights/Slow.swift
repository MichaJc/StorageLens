import Foundation

/// The usual reasons a Mac feels slow, checked together. Read only.
public enum SlowCheck {
    public struct Facts {
        public var cpu: [(name: String, percent: Double, system: Bool)] = []
        public var cores = 1
        public var memory = MemoryState()
        public var free: Int64 = 0
        public var total: Int64 = 0
        public var uptimeDays = 0
        /// 0 nominal, 1 fair, 2 serious, 3 critical.
        public var heat = 0
        public var backingUp = false
        public init() {}
    }

    /// Background jobs of macOS that people often meet in Activity Monitor.
    static let jobs: [String: String] = [
        "mds_stores": "Spotlight is indexing. It stops by itself when finished.",
        "mdworker_shared": "Spotlight is reading files. It stops by itself when finished.",
        "backupd": "Time Machine is backing up.",
        "photoanalysisd": "Photos is looking through your pictures, usually while plugged in.",
        "mediaanalysisd": "macOS is analysing pictures and video.",
        "bird": "iCloud Drive is syncing.",
        "cloudd": "iCloud is syncing.",
        "fileproviderd": "A cloud folder (iCloud, Google Drive and similar) is syncing.",
        "spotlightknowledged": "Spotlight is building its knowledge index.",
        "softwareupdated": "macOS is preparing an update.",
        "WindowServer": "Draws the screen. Many windows, displays or animations raise it.",
        "kernel_task": "macOS itself. When high it is often limiting heat.",
    ]

    public static func sections(_ f: Facts) -> [InsightSection] {
        var causes: [Insight] = []
        func add(_ title: String, _ value: String, _ note: String) {
            causes.append(Insight(title, value, note: note, status: .warning))
        }
        if f.memory.pressure > 1 {
            add("Memory is short", f.memory.pressure >= 4 ? "Critical" : "High", "Quit apps you do not need (Memory tool).")
        }
        if f.total > 0, f.free < f.total / 10 {
            add("The disk is nearly full", "\(formatBytes(f.free)) free", "macOS needs free space for swap. Free up space.")
        }
        if f.heat >= 2 { add("The Mac is hot", "Slowed down", "Give it air and close heavy apps until it cools.") }
        if f.backingUp { add("A backup is running", "Time Machine", "It ends by itself.") }
        for item in f.cpu where item.percent >= 80 {
            add("\(item.name) is busy", "\(Int(item.percent))% of one core",
                jobs[item.name] ?? (item.system ? "Part of macOS; usually temporary." : "If you are not using it, save your work and quit it."))
        }
        if f.uptimeDays >= 14 { causes.append(Insight("Not restarted for \(f.uptimeDays) days", note: "A restart clears swap and stuck programs.")) }
        if causes.isEmpty {
            causes = [Insight("Nothing obvious right now", note: "Check again while the Mac feels slow.", status: .good)]
        }
        let busiest = f.cpu.sorted { $0.percent > $1.percent }.prefix(8).map {
            Insight($0.name, "\(Int($0.percent))%", note: jobs[$0.name] ?? "")
        }
        return [
            InsightSection("Likely reasons right now", causes),
            InsightSection("Busiest programs (100% is one of \(f.cores) cores)", busiest),
            InsightSection("Other readings", [
                Insight("Swap in use", formatBytes(f.memory.swapUsed)),
                Insight("Free disk space", formatBytes(f.free)),
                Insight("Since last restart", "\(f.uptimeDays) day(s)"),
            ]),
        ]
    }

    /// Adds up `ps -axo pcpu=,comm=` per app, helpers included.
    public static func usage(_ output: String) -> [(name: String, percent: Double, system: Bool)] {
        var total: [String: Double] = [:]
        for line in output.split(separator: "\n") {
            let f = line.split(separator: " ", maxSplits: 1)
            guard f.count == 2, let cpu = Double(f[0].replacingOccurrences(of: ",", with: ".")) else { continue }
            total[ActivityMonitor.owner(f[1].trimmingCharacters(in: .whitespaces)), default: 0] += cpu
        }
        return total.compactMap { path, cpu in
            let file = (path as NSString).lastPathComponent
            let name = file.hasSuffix(".app") ? String(file.dropLast(4)) : file
            if cpu < 3 || name == "ps" || name == "StorageLens" || name == "storagelens" { return nil }
            return (name, cpu, MemoryAdvisor.isSystem(path))
        }.sorted { $0.percent > $1.percent }
    }

    public static func check() -> [InsightSection] {
        var f = Facts()
        f.cpu = usage(Probe.read("/bin/ps", ["-axo", "pcpu=,comm="], environment: ["LC_ALL": "C"]) ?? "")
        f.cores = ProcessInfo.processInfo.activeProcessorCount
        f.memory = MemoryState.current()
        let volume = VolumeInfo.current()
        f.free = volume.free
        f.total = volume.total
        f.uptimeDays = Int(volume.uptime / 86_400)
        f.heat = ProcessInfo.processInfo.thermalState.rawValue
        f.backingUp = Probe.read("/usr/bin/tmutil", ["status"])?.contains("Running = 1") ?? false
        return sections(f)
    }
}
