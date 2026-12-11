import Foundation

/// A live search by name using the index macOS keeps. Works when the Spotlight window does not. Read only.
public enum FindNow {
    public struct Hit: Identifiable {
        public let path: String
        public let isApp: Bool
        public var id: String { path }
        public var name: String {
            let file = (path as NSString).lastPathComponent
            return isApp ? (file as NSString).deletingPathExtension : file
        }
    }

    /// Opening one of these would run it, so they are only shown in Finder.
    public static func mayOpen(_ path: String) -> Bool {
        !["command", "sh", "zsh", "tool", "terminal", "scpt", "scptd", "applescript", "workflow", "pkg", "mpkg", "jar", "py"]
            .contains((path as NSString).pathExtension.lowercased()) && !(isPlainProgram(path))
    }

    static func isPlainProgram(_ path: String) -> Bool {
        var folder: ObjCBool = false
        return (path as NSString).pathExtension.isEmpty && FileManager.default.fileExists(atPath: path, isDirectory: &folder)
            && !folder.boolValue && FileManager.default.isExecutableFile(atPath: path)
    }

    static func isInside(_ path: String, _ excluded: Exclusions) -> Bool {
        var current = path
        while current.count > 1 {
            if excluded.contains(current) { return true }
            current = (current as NSString).deletingLastPathComponent
        }
        return false
    }

    /// Apps first, then names that start with the text, then shorter paths. Library internals are left out.
    public static func rank(_ paths: [String], text: String, home: String, excluded: Exclusions, limit: Int = 100) -> [Hit] {
        let wanted = text.lowercased()
        var seen = Set<String>()
        let hits = paths.filter { path in
            seen.insert(path).inserted && !isInside(path, excluded) && !path.hasPrefix(home + "/Library/")
                // Files inside an app or a hidden folder are rarely what anyone means.
                && !path.contains(".app/") && !path.contains("/.")
                // Parts of programming tools, which would otherwise crowd out your own files.
                && !["/Applications (Parallels)/", "/node_modules/", "/site-packages/", "/miniconda3/", "/anaconda3/"].contains { path.contains($0) }
        }.map { Hit(path: $0, isApp: $0.hasSuffix(".app")) }
        return Array(hits.sorted { a, b in
            func key(_ h: Hit) -> (Int, Int, Int, String) {
                (h.isApp ? 0 : 1, h.name.lowercased().hasPrefix(wanted) ? 0 : 1, h.path.split(separator: "/").count, h.name.lowercased())
            }
            return key(a) < key(b)
        }.prefix(limit))
    }

    public static func search(_ text: String, home: String = NSHomeDirectory(), excluded: Exclusions = Exclusions()) -> [Hit]? {
        let wanted = text.trimmingCharacters(in: .whitespaces)
        guard wanted.count >= 2 else { return [] }
        // "-name" takes the text as a plain name, not as a query.
        let folders = ["/Applications", "/System/Applications", home]
        var paths: [String] = []
        for folder in folders {
            guard let output = Probe.read("/usr/bin/mdfind", ["-onlyin", folder, "-name", wanted]) else { return nil }
            paths += output.split(separator: "\n").prefix(5000).map(String.init)
        }
        return rank(paths, text: wanted, home: home, excluded: excluded)
    }
}
