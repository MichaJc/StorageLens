import Foundation

public enum Safety: String, Codable {
    case safe, caution, never, unknown
}

public enum Category: String, CaseIterable {
    case caches = "Caches"
    case logs = "Logs & crash reports"
    case developer = "Developer files"
    case backups = "Backups"
    case appData = "App data"
    case models = "AI models"
    case machines = "Virtual machines"
    case apps = "Applications"
    case system = "macOS & system"
    case personal = "Your files"
    case trash = "Trash"
    case holding = "StorageLens Holding"
    case other = "Other"
}

public struct Verdict {
    public let safety: Safety
    public let category: Category
    public let title: String
    public let advice: String
    /// Number of path components the matching rule covers; equals the path depth when the item itself matched.
    public let depth: Int

    public static let unmatched = Verdict(safety: .unknown, category: .other, title: "Not in the rulebook",
                                          advice: "StorageLens does not know this. Check it before removing.", depth: 0)
}

struct Rule {
    /// "~/" = home, leading "/" = absolute, anything else = matches at any depth. "*" works inside a component.
    let pattern: String
    let safety: Safety
    let category: Category
    let title: String
    let advice: String
    /// Cannot be overridden by a more specific rule underneath.
    var locked = false
}

/// Folders the user left out of scans. Nothing inside or around them is cleaned either.
public struct Exclusions {
    public static func cloudDefaults(home: String = NSHomeDirectory()) -> [String] {
        [home + "/Library/Mobile Documents", home + "/Library/CloudStorage"]
    }

    private let paths: Set<String>

    public init(_ paths: [String] = []) {
        self.paths = Set(paths.map { Rulebook.logical($0).lowercased() })
    }

    public func contains(_ path: String) -> Bool {
        paths.contains(Rulebook.logical(path).lowercased())
    }

    /// True if `path` is an excluded folder, lies inside one, or contains one.
    public func overlaps(_ path: String) -> Bool {
        let p = Rulebook.logical(path).lowercased() + "/"
        return paths.contains { p.hasPrefix($0 + "/") || ($0 + "/").hasPrefix(p) }
    }
}

public struct Rulebook {
    public let home: String
    private let compiled: [(rule: Rule, parts: [String], anchored: Bool)]

    public init(home: String = NSHomeDirectory()) {
        let home = Rulebook.logical(home)
        self.home = home
        compiled = Rulebook.rules.map { rule in
            var p = rule.pattern
            if p.hasPrefix("~/") { p = home + p.dropFirst(1) }
            return (rule, Rulebook.components(p), p.hasPrefix("/"))
        }
    }

    /// Maps the APFS data volume path back to the path users know.
    public static func logical(_ path: String) -> String {
        let prefix = "/System/Volumes/Data"
        if path == prefix { return "/" }
        if path.hasPrefix(prefix + "/") { return String(path.dropFirst(prefix.count)) }
        return path
    }

    static func components(_ path: String) -> [String] {
        path.split(separator: "/").map { $0.lowercased() }   // APFS is case-insensitive by default
    }

    private static func matches(_ pattern: String, _ name: String) -> Bool {
        pattern.contains("*") ? fnmatch(pattern, name, 0) == 0 : pattern == name
    }

    public func verdict(for path: String) -> Verdict {
        let parts = Rulebook.components(Rulebook.logical(path))
        var best: (Rule, Int, Int)?   // rule, depth reached, how specific
        var locked: (Rule, Int)?
        let homeParts = Rulebook.components(home)
        let inHome = parts.count >= homeParts.count && Array(parts.prefix(homeParts.count)) == homeParts
        for (rule, pattern, anchored) in compiled {
            // Rules about system paths never apply to things inside the home folder.
            if inHome && rule.pattern.hasPrefix("/") { continue }
            guard pattern.count <= parts.count else { continue }
            var end: Int?
            let starts = anchored ? 0...0 : 0...(parts.count - pattern.count)
            for start in starts where zip(pattern, parts[start...]).allSatisfy({ Rulebook.matches($0, $1) }) {
                end = start + pattern.count
            }
            guard let end else { continue }
            if rule.locked { locked = (rule, end) }
            // The deeper match wins; at equal depth, the pattern with more literal text.
            let literal = pattern.joined(separator: "/").filter { $0 != "*" }.count
            if best == nil || (end, literal) > (best!.1, best!.2) { best = (rule, end, literal) }
        }
        guard let (rule, depth) = locked ?? best.map({ ($0.0, $0.1) }) else { return .unmatched }
        return Verdict(safety: rule.safety, category: rule.category, title: rule.title, advice: rule.advice, depth: depth)
    }

    /// Why this path may not be removed as a whole, or nil if the rules allow it.
    /// This is a check on the path alone; `Cleaner` also inspects what is inside.
    public func blockReason(for path: String) -> String? {
        let logical = Rulebook.logical(path)
        let parts = Rulebook.components(logical)
        let homeParts = Rulebook.components(home)
        if parts.contains("..") || !logical.hasPrefix("/") { return "Not a plain absolute path." }
        guard parts.count > homeParts.count, Array(parts.prefix(homeParts.count)) == homeParts else {
            return "Only items inside your home folder can be removed."
        }
        let relative = parts.dropFirst(homeParts.count).joined(separator: "/")
        if Rulebook.containers.contains(relative) {
            return "This is a standard folder. Pick items inside it instead."
        }
        if parts.dropLast().contains(where: { $0.hasSuffix(".app") }) {
            return "Part of an application. Removing it would break the app."
        }
        let v = verdict(for: logical)
        if v.safety == .never { return "Protected: \(v.title)." }
        for (rule, pattern, anchored) in compiled where rule.safety == .never && anchored && pattern.count > parts.count {
            if zip(parts, pattern).allSatisfy({ Rulebook.matches($1, $0) }) {
                return "Contains protected data: \(rule.title)."
            }
        }
        return nil
    }

    /// Home-relative folders that are never removed themselves (lowercased).
    private static let containers: Set<String> = [
        "desktop", "documents", "downloads", "pictures", "movies", "music", "public", "applications",
        "library", "library/application support", "library/caches", "library/logs", "library/containers",
        "library/group containers", "library/preferences", "library/developer", ".config", ".local", ".trash",
    ]

    private static let rebuild = "Rebuilt automatically when needed."

    static let rules: [Rule] = {
        func never(_ p: String, _ t: String, _ a: String, _ c: Category = .system) -> Rule {
            Rule(pattern: p, safety: .never, category: c, title: t, advice: a, locked: true)
        }
        func safe(_ p: String, _ c: Category, _ t: String, _ a: String = rebuild) -> Rule {
            Rule(pattern: p, safety: .safe, category: c, title: t, advice: a)
        }
        func care(_ p: String, _ c: Category, _ t: String, _ a: String) -> Rule {
            Rule(pattern: p, safety: .caution, category: c, title: t, advice: a)
        }
        // System areas are not "locked": caches and logs underneath keep their own category.
        func system(_ p: String, _ t: String) -> Rule {
            Rule(pattern: p, safety: .never, category: .system, title: t, advice: "Managed by macOS. Leave it alone.")
        }
        return [
            // Irreplaceable or security-relevant
            never("keychains", "Keychains", "Holds your passwords and certificates.", .other),
            never("*.keychain-db", "Keychain", "Holds your passwords and certificates.", .other),
            never("*.photoslibrary", "Photos library", "Your photos. Manage them in the Photos app.", .personal),
            never("*.musiclibrary", "Music library", "Manage it in the Music app.", .personal),
            never("*.tvlibrary", "TV library", "Manage it in the TV app.", .personal),
            never("~/.ssh", "SSH keys", "Losing these locks you out of servers.", .other),
            never("~/.gnupg", "GPG keys", "Your encryption keys.", .other),
            never("~/.claude", "Claude Code data", "Your Claude settings and history.", .other),
            never("~/Library/Mail", "Mail", "Manage mail in the Mail app.", .appData),
            never("~/Library/Messages", "Messages", "Manage attachments in the Messages app or System Settings.", .appData),
            never("~/Library/Mobile Documents", "iCloud Drive", "Deleting here deletes from iCloud on all devices.", .personal),
            never("~/Library/CloudStorage", "Cloud storage", "Deleting here deletes from the cloud service.", .personal),
            never("~/Library/Application Support/AddressBook", "Contacts", "Your contacts.", .appData),
            never("~/Library/Calendars", "Calendars", "Your calendars.", .appData),
            never("~/Library/Application Support/StorageLens", "StorageLens data", "Manage this in the Holding view.", .holding),

            system("/System", "macOS"),
            system("/usr", "System tools"),
            system("/bin", "System tools"),
            system("/sbin", "System tools"),
            system("/Library", "System-wide library"),
            system("/private", "System runtime data"),
            Rule(pattern: "/private/var/vm", safety: .never, category: .system, title: "Swap and sleep image",
                 advice: "A restart shrinks this. Never delete by hand."),
            care("/usr/local", .developer, "Manually installed tools", "Remove with the tool that installed it."),
            care("/opt/homebrew", .developer, "Homebrew", "Use `brew cleanup` or `brew uninstall`."),
            care("/Library/Caches", .caches, "System caches", "Usually safe, needs admin rights."),
            care("/Library/Logs", .logs, "System logs", "Usually safe, needs admin rights."),
            care("/private/var/log", .logs, "System logs", "Needs admin rights."),
            care("/private/var/folders", .caches, "Temporary files", "macOS clears these; a restart helps."),
            care("/Applications", .apps, "Applications", "Uninstall apps you no longer use."),
            care("~/Applications", .apps, "Your applications", "Uninstall apps you no longer use."),

            // Caches and logs
            safe("~/Library/Caches/*", .caches, "App cache"),
            care("~/Library/Caches/com.apple.*", .caches, "Apple cache", "Managed by macOS; little to gain."),
            care("~/Library/Caches/CloudKit", .caches, "iCloud cache", "Managed by macOS."),
            care("~/.cache/*", .caches, "Tool cache or downloads", "May hold large downloads or models. Check before removing."),
            care("~/.cache/huggingface", .models, "Downloaded AI models", "Can be downloaded again, but that is large and slow. Local-only or gated models may be lost."),
            safe("~/.cache/pip", .caches, "pip cache"),
            safe("~/.cache/uv", .caches, "uv cache"),
            safe("~/Library/Logs/*", .logs, "App logs", "Only needed to diagnose problems."),
            safe("~/Library/Application Support/*/Cache", .caches, "App cache"),
            safe("~/Library/Application Support/*/Code Cache", .caches, "App cache"),
            safe("~/Library/Application Support/*/GPUCache", .caches, "Graphics cache"),
            safe("~/Library/Application Support/*/CachedData", .caches, "App cache"),
            safe("~/Library/Application Support/*/CachedExtensionVSIXs", .caches, "Extension installers"),

            // Developer
            safe("~/Library/Developer/Xcode/DerivedData", .developer, "Xcode build output"),
            safe("~/Library/Developer/CoreSimulator/Caches", .developer, "Simulator cache"),
            care("~/Library/Developer/Xcode/iOS DeviceSupport", .developer, "iOS device support", "Re-created when you connect that device again."),
            care("~/Library/Developer/Xcode/Archives", .developer, "Xcode archives", "Needed to symbolicate or re-export shipped builds."),
            care("~/Library/Developer/CoreSimulator/Devices", .developer, "Simulator devices", "Contains simulator app data. Prefer `xcrun simctl delete unavailable`."),
            safe("~/.npm/_cacache", .developer, "npm download cache"),
            safe("~/.gradle/caches", .developer, "Gradle cache"),
            safe("~/.cargo/registry", .developer, "Rust package cache"),
            safe("~/.platformio/.cache", .developer, "PlatformIO cache"),
            care("~/.platformio/packages", .developer, "PlatformIO toolchains", "Downloaded again on the next build (needs internet)."),
            care("~/.platformio/platforms", .developer, "PlatformIO platforms", "Downloaded again on the next build (needs internet)."),
            safe(".pio", .developer, "PlatformIO build output"),
            care("node_modules", .developer, "Node packages", "Restore with `npm install` in that project."),
            care("~/.nvm/versions", .developer, "Node versions", "Remove old ones with `nvm uninstall`."),
            care("~/Library/Containers/com.docker.docker", .developer, "Docker data", "Holds images and volumes. Prefer `docker system prune`."),

            // AI models and virtual machines
            care("~/.ollama/models", .models, "Ollama models", "Remove single models with `ollama rm`; deleting files by hand can break others."),
            care("~/.lmstudio/models", .models, "LM Studio models", "Can usually be downloaded again. Remove ones you no longer use."),
            care("*.pvm", .machines, "Parallels virtual machine", "A whole computer with its files. Removing it loses everything inside unless backed up."),
            care("*.utm", .machines, "UTM virtual machine", "A whole computer with its files. Removing it loses everything inside unless backed up."),
            care("~/miniconda3/pkgs", .developer, "Conda package cache", "Prefer `conda clean --all`."),

            // Backups, trash, personal
            care("~/Library/Application Support/MobileSync/Backup", .backups, "iPhone/iPad backups", "Check you have a newer backup before removing."),
            care("~/.Trash/*", .trash, "In the Trash", "Empty the Trash in Finder if you no longer need it."),
            care("~/Downloads/*", .personal, "Download", "Often forgotten installers. Check first."),
            care("~/Documents", .personal, "Your documents", "Your own files."),
            care("~/Desktop", .personal, "Your desktop", "Your own files."),
            care("~/Pictures", .personal, "Your pictures", "Your own files."),
            care("~/Movies", .personal, "Your movies", "Your own files."),
            care("~/Music", .personal, "Your music", "Your own files."),
            care("~/Library/Application Support/*", .appData, "App data", "May hold settings or documents of that app."),
            care("~/Library/Containers/*", .appData, "Sandboxed app data", "May hold settings or documents of that app."),
            care("~/Library/Group Containers/*", .appData, "Shared app data", "Shared between apps of one developer."),
        ]
    }()
}
