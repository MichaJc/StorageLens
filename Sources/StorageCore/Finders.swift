import Foundation
import CoreServices

/// Search within the last scan.
public enum NodeSearch {
    public enum Kind: String, CaseIterable, Identifiable {
        case all = "Anything", folders = "Folders", video = "Video", images = "Images", audio = "Audio",
             archives = "Archives and disk images", models = "AI models", documents = "Documents"
        public var id: String { rawValue }
        var extensions: Set<String> {
            switch self {
            case .all, .folders: []
            case .video: ["mp4", "mov", "mkv", "avi", "m4v", "webm", "braw", "mxf"]
            case .images: ["jpg", "jpeg", "png", "heic", "tif", "tiff", "psd", "raw", "dng", "cr2", "nef", "arw"]
            case .audio: ["mp3", "wav", "aif", "aiff", "flac", "m4a", "caf"]
            case .archives: ["zip", "tar", "gz", "tgz", "rar", "7z", "dmg", "pkg", "iso", "xip", "zst", "bz2", "xz"]
            case .models: ["gguf", "safetensors", "ckpt", "pt", "pth", "bin", "onnx", "mlmodel"]
            case .documents: ["pdf", "doc", "docx", "ppt", "pptx", "xls", "xlsx", "key", "pages", "numbers"]
            }
        }
    }

    /// Largest first. Only what the scan keeps: folders over 1 MB and files over 10 MB.
    public static func find(_ root: Node, text: String, kind: Kind = .all, minimum: Int64 = 0, limit: Int = 300) -> [Node] {
        let words = text.lowercased().split(separator: " ").map(String.init)
        var found: [Node] = []
        func visit(_ node: Node) {
            guard node.size >= minimum else { return }   // children are never larger
            let name = node.name.lowercased()
            let fits: Bool = switch kind {
            case .all: true
            case .folders: node.isDirectory
            default: !node.isDirectory && kind.extensions.contains((name as NSString).pathExtension)
            }
            if fits, node.parent != nil, words.allSatisfy(name.contains) { found.append(node) }
            node.children.forEach(visit)
        }
        visit(root)
        return Array(found.sorted { $0.size > $1.size }.prefix(limit))
    }
}

public struct AppUsage: Identifiable {
    public let app: AppInfo
    public let size: Int64
    public let lastUsed: Date?
    /// Built only for Intel processors, so it needs Rosetta.
    public let intelOnly: Bool
    /// Files matched to the app by its exact bundle ID.
    public let dataSize: Int64
    public var total: Int64 { size + dataSize }
    /// Other places holding an app with the same bundle ID.
    public var copies: [String] = []
    public var id: String { app.path }
}

public enum AppInsights {
    public static func intelOnly(architectures: [Int]) -> Bool {
        architectures.contains(NSBundleExecutableArchitectureX86_64) && !architectures.contains(NSBundleExecutableArchitectureARM64)
    }

    /// Apps with the same identity found elsewhere, for example left in Downloads.
    public static func copies(of apps: [AppInfo], in folders: [String]) -> [String: [String]] {
        var places: [String: Set<String>] = [:]
        for app in apps { places[app.bundleID, default: []].insert(app.path) }
        for folder in folders {
            for name in (try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? [] where name.hasSuffix(".app") {
                if let app = Uninstaller.info(folder + "/" + name), places[app.bundleID] != nil { places[app.bundleID]?.insert(app.path) }
            }
        }
        var result: [String: [String]] = [:]
        for app in apps {
            let others = (places[app.bundleID] ?? []).subtracting([app.path])
            if !others.isEmpty { result[app.path] = others.sorted() }
        }
        return result
    }

    public static func read(_ apps: [AppInfo], uninstaller: Uninstaller? = nil, cancelled: () -> Bool = { false }) -> [AppUsage] {
        let home = uninstaller?.rules.home ?? NSHomeDirectory()
        let others = copies(of: apps, in: [home + "/Downloads", home + "/Desktop"])
        return apps.compactMap { app -> AppUsage? in
            if cancelled() { return nil }
            let item = MDItemCreate(nil, app.path as CFString)
            let used = item.flatMap { MDItemCopyAttribute($0, kMDItemLastUsedDate) as? Date }
            let architectures = Bundle(path: app.path)?.executableArchitectures?.map { $0.intValue } ?? []
            let data = uninstaller?.related(app).filter { $0.certain }.reduce(0) { $0 + $1.size } ?? 0
            return AppUsage(app: app, size: ModelStore.measure(app.path).size, lastUsed: used,
                            intelOnly: intelOnly(architectures: architectures), dataSize: data, copies: others[app.path] ?? [])
        }.sorted { $0.total > $1.total }
    }
}

public enum ScreenCaptures {
    static let prefixes = ["screenshot ", "screen shot ", "screen recording ", "bildschirmfoto ", "bildschirmaufnahme ",
                           "capture d’écran ", "enregistrement de l’écran "]
    static let endings: Set<String> = ["png", "jpg", "jpeg", "heic", "mov", "mp4", "gif", "tiff"]

    public static func isCapture(_ name: String) -> Bool {
        let lower = name.lowercased()
        return endings.contains((lower as NSString).pathExtension) && prefixes.contains { lower.hasPrefix($0) }
    }

    public static func find(home: String = NSHomeDirectory(), excluded: Exclusions = Exclusions(),
                            cancelled: () -> Bool = { false }) -> [FileEntry] {
        var found: [FileEntry] = []
        FileSearch.walk(FileSearch.defaultRoots(home: home), minimum: 1, excluded: excluded, cancelled: cancelled) { path, st in
            guard isCapture((path as NSString).lastPathComponent) else { return }
            found.append(FileEntry(path: path, size: Int64(st.st_blocks) * 512,
                                   date: Date(timeIntervalSince1970: TimeInterval(st.st_mtimespec.tv_sec)), dateKind: "Changed"))
        }
        return found.sorted { $0.date < $1.date }
    }
}

/// Remembers which startup items were already there, to point out new and changed ones.
public struct StartupMemory {
    public enum Change: String { case new = "New", changed = "Changed" }
    public let url: URL
    public init(url: URL) { self.url = url }

    private func signature(_ item: StartupItem) -> String {
        let modified = (try? FileManager.default.attributesOfItem(atPath: item.plist))?[.modificationDate] as? Date
        return item.program + "|" + String(Int(modified?.timeIntervalSince1970 ?? 0))
    }

    /// What differs from the remembered list. Empty the first time, when there is nothing to compare with.
    public func differences(_ items: [StartupItem]) -> [String: Change] {
        guard let data = try? Data(contentsOf: url),
              let seen = try? JSONDecoder().decode([String: String].self, from: data) else { return [:] }
        var result: [String: Change] = [:]
        for item in items {
            if let old = seen[item.plist] { if old != signature(item) { result[item.plist] = .changed } }
            else { result[item.plist] = .new }
        }
        return result
    }

    public func remember(_ items: [StartupItem]) {
        let seen = Dictionary(items.map { ($0.plist, signature($0)) }, uniquingKeysWith: { a, _ in a })
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? JSONEncoder().encode(seen).write(to: url, options: .atomic)
    }
}
