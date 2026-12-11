import Foundation

public struct MemoryApp: Identifiable {
    public enum Kind: Int {
        case suggested, optional, careful, system, commandLine
    }
    public let name: String
    public let path: String
    public let memory: Int64
    public let processes: Int
    public let kind: Kind
    public let advice: String
    public var id: String { path }
    /// Only ordinary apps are offered for quitting; background and system processes never are.
    public var canQuit: Bool { kind == .suggested || kind == .optional || kind == .careful }
}

public struct MemoryState {
    public var total: Int64 = 0
    public var compressed: Int64 = 0
    public var swapUsed: Int64 = 0
    /// 1 normal, 2 high, 4 critical, as macOS reports it.
    public var pressure = 1

    public init() {}

    public static func current() -> MemoryState {
        var state = MemoryState()
        state.total = Int64(Foundation.ProcessInfo.processInfo.physicalMemory)
        var level: Int32 = 1
        var size = MemoryLayout<Int32>.size
        if sysctlbyname("kern.memorystatus_vm_pressure_level", &level, &size, nil, 0) == 0 { state.pressure = Int(level) }
        var swap = xsw_usage()
        size = MemoryLayout<xsw_usage>.size
        if sysctlbyname("vm.swapusage", &swap, &size, nil, 0) == 0 { state.swapUsed = Int64(swap.xsu_used) }
        var vm = vm_statistics64()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64>.size / MemoryLayout<integer_t>.size)
        let status = withUnsafeMutablePointer(to: &vm) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics64(mach_host_self(), HOST_VM_INFO64, $0, &count)
            }
        }
        if status == KERN_SUCCESS { state.compressed = Int64(vm.compressor_page_count) * Int64(getpagesize()) }
        return state
    }
}

public enum MemoryAdvisor {
    /// Apps that often host work in progress, such as coding agents, builds or virtual machines.
    static let careful = ["claude", "terminal", "iterm", "visual studio code", "cursor", "xcode", "docker", "parallels", "utm",
                          "codex", "ollama", "lm studio", "anythingllm"]

    public static func isSystem(_ path: String) -> Bool {
        ["/System/", "/usr/libexec/", "/usr/sbin/", "/sbin/", "/Library/Apple/"].contains { path.hasPrefix($0) }
    }

    /// `regular` have a Dock icon, `accessory` live in the menu bar or background; both are app bundle paths.
    public static func describe(name: String, path: String, memory: Int64, processes: Int,
                                regular: Set<String>, accessory: Set<String>, frontmost: String?) -> MemoryApp {
        func make(_ kind: MemoryApp.Kind, _ advice: String) -> MemoryApp {
            MemoryApp(name: name, path: path, memory: memory, processes: processes, kind: kind, advice: advice)
        }
        let isApp = regular.contains(path) || accessory.contains(path)
        if name == "Finder" || isSystem(path) && !(isApp && path.hasPrefix("/System/Applications/")) {
            return make(.system, "Part of macOS. It manages its own memory; leave it running.")
        }
        guard isApp else { return make(.commandLine, "Background or command line process. Close it from whatever started it.") }
        if careful.contains(where: { name.lowercased().contains($0) }) {
            return make(.careful, "May be running an agent, model, build or virtual machine. Check before quitting.")
        }
        if path == frontmost { return make(.optional, "You are using it right now.") }
        if memory >= 500_000_000 { return make(.suggested, "Uses a lot of memory and is not in front. Quit it if you are done.") }
        return make(.optional, "Small; quitting gains little.")
    }

    /// Memory per app, helpers included, largest first. Read-only.
    public static func apps(regular: Set<String>, accessory: Set<String>, frontmost: String?) -> [MemoryApp] {
        var total: [String: (memory: Int64, count: Int)] = [:]
        for p in ActivityMonitor.processes() where p.pid != getpid() {
            let path = ActivityMonitor.owner(p.path)
            let memory = ActivityMonitor.sample(p.pid)?.memory ?? p.rss
            total[path, default: (0, 0)].memory += memory
            total[path, default: (0, 0)].count += 1
        }
        return total.compactMap { path, use in
            let name = ((path as NSString).lastPathComponent as NSString).deletingPathExtension
            if use.memory < 100_000_000 || name == "kernel_task" || name == "StorageLens" { return nil }
            return describe(name: name, path: path, memory: use.memory, processes: use.count,
                            regular: regular, accessory: accessory, frontmost: frontmost)
        }.sorted { $0.memory > $1.memory }
    }
}
