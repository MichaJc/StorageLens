import Foundation

/// What one app (with its helper processes) used during a measuring window.
public struct Usage: Identifiable {
    public let name: String
    public let path: String
    public var processes = 0
    public var cpu: Double = 0          // percent of one core
    public var memory: Int64 = 0
    public var written: Int64 = 0       // bytes during the window
    public var diskKnown = true
    public var hasWindow = false
    public var flags: [String] = []
    public var signature: Signature?
    public var id: String { path }

    public init(name: String, path: String) {
        self.name = name
        self.path = path
    }
}

public enum ActivityMonitor {
    struct Sample { var cpu: Double; var written: UInt64; var memory: Int64 }

    static func sample(_ pid: pid_t) -> Sample? {
        var info = rusage_info_v4()
        let status = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(pid, RUSAGE_INFO_V4, $0) }
        }
        guard status == 0 else { return nil }
        var base = mach_timebase_info_data_t()
        mach_timebase_info(&base)
        let nanoseconds = Double(info.ri_user_time + info.ri_system_time) * Double(base.numer) / Double(base.denom)
        return Sample(cpu: nanoseconds / 1e9, written: info.ri_diskio_byteswritten, memory: Int64(info.ri_phys_footprint))
    }

    struct Process { let pid: pid_t; let cpu: Double; let rss: Int64; let path: String }

    static func processes() -> [Process] {
        let task = Foundation.Process()
        task.executableURL = URL(fileURLWithPath: "/bin/ps")
        task.arguments = ["-axo", "pid=,pcpu=,rss=,comm="]
        let pipe = Pipe()
        task.standardOutput = pipe
        guard (try? task.run()) != nil else { return [] }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        task.waitUntilExit()
        return String(decoding: data, as: UTF8.self).split(separator: "\n").compactMap { line in
            let f = line.split(separator: " ", maxSplits: 3, omittingEmptySubsequences: true)
            guard f.count == 4, let pid = pid_t(f[0]), let cpu = Double(f[1]), let rss = Int64(f[2]) else { return nil }
            return Process(pid: pid, cpu: cpu, rss: rss * 1024, path: String(f[3]))
        }
    }

    /// Helpers inside an app bundle count towards the outermost app.
    static func owner(_ path: String) -> String {
        if let r = path.range(of: ".app/") { return String(path[..<r.lowerBound]) + ".app" }
        return path
    }

    static let ignored: Set<String> = ["kernel_task", "windowserver", "mds", "mds_stores", "mdworker", "mdworker_shared",
                                       "launchd", "storagelens", "storagelens.app", "ps"]

    public static func flags(_ u: Usage, seconds: Double) -> [String] {
        var result: [String] = []
        let background = u.hasWindow ? "" : " while it has no window"
        if u.cpu >= (u.hasWindow ? 100 : 25) { result.append("Uses \(Int(u.cpu))% processor\(background).") }
        let perHour = Double(u.written) / seconds * 3600
        if perHour >= 2e9 { result.append("Writes to the SSD at \(formatBytes(Int64(perHour))) per hour.") }
        if u.memory >= (u.hasWindow ? 6_000_000_000 : 1_500_000_000) { result.append("Holds \(formatBytes(u.memory)) of memory\(background).") }
        return result
    }

    /// Measures for `seconds`. `windowed` holds paths of apps that have a window or Dock icon.
    public static func measure(seconds: Double, windowed: Set<String>) async -> [Usage] {
        let before = Dictionary(processes().compactMap { p in sample(p.pid).map { (p.pid, $0) } }, uniquingKeysWith: { a, _ in a })
        let start = Date()
        try? await Task.sleep(nanoseconds: UInt64(seconds * 1e9))
        if Task.isCancelled { return [] }
        let elapsed = Date().timeIntervalSince(start)
        var apps: [String: Usage] = [:]
        for p in processes() {
            let path = owner(p.path)
            let name = ((path as NSString).lastPathComponent as NSString).deletingPathExtension
            if ignored.contains(name.lowercased()) || p.pid == getpid() { continue }
            var u = apps[path] ?? Usage(name: name, path: path)
            u.processes += 1
            u.hasWindow = windowed.contains(path)
            if let now = sample(p.pid), let old = before[p.pid] {
                u.cpu += max(0, now.cpu - old.cpu) / elapsed * 100
                u.written += Int64(now.written >= old.written ? now.written - old.written : 0)
                u.memory += now.memory
            } else {
                // Other users' processes only report what `ps` shows.
                u.cpu += p.cpu
                u.memory += p.rss
                u.diskKnown = false
            }
            apps[path] = u
        }
        var result = Array(apps.values)
        for i in result.indices {
            result[i].flags = flags(result[i], seconds: elapsed)
            if !result[i].flags.isEmpty, MemoryAdvisor.isSystem(result[i].path) {
                result[i].flags.append("This is part of macOS; usually temporary background work.")
            }
            if !result[i].flags.isEmpty, result[i].path.hasPrefix("/") {
                result[i].signature = Signature.of(result[i].path).0
                if let s = result[i].signature, s == .unsigned || s == .adHoc { result[i].flags.append("Program is \(s.label).") }
            }
        }
        return result.sorted { ($0.flags.count, $0.cpu, $0.memory) > ($1.flags.count, $1.cpu, $1.memory) }
    }
}
