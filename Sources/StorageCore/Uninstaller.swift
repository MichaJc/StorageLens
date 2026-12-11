import Foundation
import Security

public struct AppInfo: Identifiable {
    public let path: String
    public let name: String
    public let bundleID: String
    public var id: String { path }
}

public struct RelatedFile: Identifiable {
    public let path: String
    public let size: Int64
    public let note: String
    /// Matched by exact bundle ID, so it is ticked in advance.
    public let certain: Bool
    public var id: String { path }
}

public struct Uninstaller {
    public let rules: Rulebook
    public let appRoots: [String]
    public let systemLibrary: String

    public init(rules: Rulebook = Rulebook(), appRoots: [String]? = nil, systemLibrary: String = "/Library") {
        self.rules = rules
        self.appRoots = appRoots ?? ["/Applications", rules.home + "/Applications"]
        self.systemLibrary = systemLibrary
    }

    public static func info(_ path: String) -> AppInfo? {
        guard let plist = NSDictionary(contentsOfFile: path + "/Contents/Info.plist"),
              let id = plist["CFBundleIdentifier"] as? String else { return nil }
        return AppInfo(path: path, name: ((path as NSString).lastPathComponent as NSString).deletingPathExtension, bundleID: id)
    }

    /// Apps directly in an applications folder or one folder below. Never looks inside an app.
    public func apps() -> [AppInfo] {
        let fm = FileManager.default
        var result: [AppInfo] = []
        func look(_ folder: String, depth: Int) {
            for name in (try? fm.contentsOfDirectory(atPath: folder)) ?? [] {
                let path = folder + "/" + name
                if name.hasSuffix(".app") {
                    if let app = Self.info(path), !app.bundleID.hasPrefix("com.apple."), app.bundleID != "local.storagelens" {
                        result.append(app)
                    }
                } else if depth == 0, !name.hasPrefix(".") {
                    look(path, depth: 1)
                }
            }
        }
        appRoots.forEach { look($0, depth: 0) }
        return result.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    /// Why this app must be removed with its maker's uninstaller instead, or nil.
    public func refusal(_ app: AppInfo) -> String? {
        let fm = FileManager.default
        let advice = " Use the maker's uninstaller, otherwise parts keep running."
        if fm.fileExists(atPath: app.path + "/Contents/Library/SystemExtensions") { return "It installs a system extension." + advice }
        if fm.fileExists(atPath: app.path + "/Contents/Library/LaunchDaemons") { return "It installs a background service." + advice }
        let vendor = app.bundleID.split(separator: ".").prefix(2).joined(separator: ".").lowercased()
        for name in (try? fm.contentsOfDirectory(atPath: systemLibrary + "/PrivilegedHelperTools")) ?? []
        where name.lowercased().hasPrefix(vendor + ".") {
            return "It (or its maker) has a helper with admin rights: \(name)." + advice
        }
        for name in (try? fm.contentsOfDirectory(atPath: systemLibrary + "/LaunchDaemons")) ?? [] {
            let text = (NSDictionary(contentsOfFile: systemLibrary + "/LaunchDaemons/" + name)?.description ?? "").lowercased()
            if name.lowercased().hasPrefix(vendor + ".") || text.contains(app.path.lowercased()) {
                return "A system service belongs to it: \(name)." + advice
            }
        }
        let folder = (app.path as NSString).deletingLastPathComponent
        for prefix in ["Remove ", "Uninstall "] where fm.fileExists(atPath: folder + "/" + prefix + app.name + ".app") {
            return "It ships with \(prefix)\(app.name)." + advice
        }
        if !appRoots.contains(folder) {
            for name in (try? fm.contentsOfDirectory(atPath: folder)) ?? []
            where name.lowercased().contains("uninstall") || name.lowercased().hasPrefix("remove ") {
                return "It ships with \(name)." + advice
            }
        }
        return nil
    }

    private static func size(_ path: String) -> Int64 {
        var st = stat()
        guard lstat(path, &st) == 0 else { return 0 }
        return st.st_mode & S_IFMT == S_IFDIR ? (Scanner.scan(path)?.root.size ?? 0) : Int64(st.st_blocks) * 512
    }

    public func appSize(_ app: AppInfo) -> Int64 { Self.size(app.path) }

    private static let exactPlaces = [
        "Application Support/%", "Caches/%", "Preferences/%.plist", "Containers/%", "Logs/%",
        "Saved Application State/%.savedState", "HTTPStorages/%", "WebKit/%", "LaunchAgents/%.plist",
    ]

    public func related(_ app: AppInfo) -> [RelatedFile] {
        var result: [RelatedFile] = []
        var seen = Set<String>()
        func add(_ relative: String, _ note: String, certain: Bool) {
            let path = rules.home + "/Library/" + relative
            guard !seen.contains(path.lowercased()), FileManager.default.fileExists(atPath: path),
                  rules.blockReason(for: path) == nil else { return }
            seen.insert(path.lowercased())
            result.append(RelatedFile(path: path, size: Self.size(path), note: note, certain: certain))
        }
        // A bundle ID needs at least three parts to be specific enough to match on.
        if app.bundleID.split(separator: ".").count >= 3 {
            for place in Self.exactPlaces {
                add(place.replacingOccurrences(of: "%", with: app.bundleID), "Matches the app's identifier", certain: true)
            }
        }
        let generic: Set<String> = ["code", "app", "helper", "player", "studio", "editor", "update", "service", "google", "adobe"]
        if app.name.count >= 4, !generic.contains(app.name.lowercased()) {
            for place in ["Application Support/", "Caches/", "Logs/"] {
                add(place + app.name, "Same name as the app; check it", certain: false)
            }
        }
        return result.sorted { $0.size > $1.size }
    }

    /// Files named after a bundle ID for which no installed app is known. `isInstalled` asks the system.
    public func leftovers(isInstalled: (String) -> Bool) -> [RelatedFile] {
        let known = apps().map { $0.bundleID.lowercased() }
        let fm = FileManager.default
        var result: [RelatedFile] = []
        for (place, suffix) in [("Application Support", ""), ("Caches", ""), ("Containers", ""),
                                ("Preferences", ".plist"), ("Saved Application State", ".savedState")] {
            let folder = rules.home + "/Library/" + place
            for name in (try? fm.contentsOfDirectory(atPath: folder)) ?? [] where name.hasSuffix(suffix) {
                let id = String(name.dropLast(suffix.count))
                let parts = id.split(separator: ".").map(String.init)
                guard parts.count >= 3, ["com", "org", "net", "io", "de", "ch", "app", "co", "me"].contains(parts[0].lowercased()),
                      !id.lowercased().hasPrefix("com.apple.") else { continue }
                // A helper belongs to its parent app; any installed app of the same maker also counts.
                let vendor = parts.prefix(2).joined(separator: ".").lowercased() + "."
                if known.contains(where: { $0.hasPrefix(vendor) }) { continue }
                if (3...parts.count).contains(where: { isInstalled(parts.prefix($0).joined(separator: ".")) }) { continue }
                let path = folder + "/" + name
                let bytes = Self.size(path)
                if bytes >= 1_000_000, rules.blockReason(for: path) == nil {
                    result.append(RelatedFile(path: path, size: bytes, note: "No installed app found for \(id)", certain: false))
                }
            }
        }
        return result.sorted { $0.size > $1.size }
    }
}

extension Cleaner {
    /// The only way anything outside the home folder is moved: a whole third-party app.
    public func checkApp(_ path: String, uninstaller: Uninstaller, running: Set<String>) throws {
        let parent = (path as NSString).deletingLastPathComponent
        let grandparent = (parent as NSString).deletingLastPathComponent
        guard path.hasSuffix(".app"), !path.contains("/../"),
              uninstaller.appRoots.contains(parent) || uninstaller.appRoots.contains(grandparent), !parent.hasSuffix(".app")
        else { throw CleanError("Only apps in an Applications folder can be uninstalled.") }
        var st = stat()
        guard lstat(path, &st) == 0, st.st_mode & S_IFMT == S_IFDIR else { throw CleanError("Not an app folder.") }
        guard let resolved = realpath(parent, nil) else { throw CleanError("Cannot resolve the folder.") }
        defer { free(resolved) }
        guard Rulebook.logical(String(cString: resolved)).lowercased() == parent.lowercased() else {
            throw CleanError("A parent folder is a link to another place.")
        }
        guard let app = Uninstaller.info(path) else { throw CleanError("Cannot read the app's identifier.") }
        if app.bundleID.hasPrefix("com.apple.") || app.bundleID == "local.storagelens" { throw CleanError("This app is protected.") }
        if running.contains(where: { $0.lowercased() == app.bundleID.lowercased() }) { throw CleanError("Quit the app first.") }
        if excluded.overlaps(path) { throw CleanError("It is in a folder you excluded.") }
        if let reason = uninstaller.refusal(app) { throw CleanError(reason) }
    }

    @discardableResult
    public func holdApp(_ path: String, size: Int64, uninstaller: Uninstaller, running: Set<String>,
                        source: String) throws -> HeldItem {
        try recorded(.moved, path, size: size, source: source) {
            try checkApp(path, uninstaller: uninstaller, running: running)
            return try move(path, size: size)
        }
    }
}
