import Foundation

public enum Snapshots {
    /// The date part `tmutil` expects, or nil for snapshots that are not Time Machine's own.
    public static func date(of name: String) -> String? {
        let prefix = "com.apple.TimeMachine."
        guard name.hasPrefix(prefix) else { return nil }
        let date = name.dropFirst(prefix.count).replacingOccurrences(of: ".local", with: "")
        return date.range(of: "^[0-9]{4}-[0-9]{2}-[0-9]{2}-[0-9]{6}$", options: .regularExpression) != nil ? date : nil
    }

    /// Permanent. Only call after the user has confirmed. Always recorded.
    public static func delete(_ name: String, cleaner: Cleaner, source: String, executable: String = "/usr/bin/tmutil") throws {
        try cleaner.recorded(.deleted, "Time Machine snapshot \(name)", size: 0, source: source) {
            guard let date = date(of: name) else { throw CleanError("Not a Time Machine snapshot.") }
            try Command.run(executable, ["deletelocalsnapshots", date])
        }
    }
}

public struct CloudFile: Identifiable {
    public let path: String
    public let size: Int64
    public var id: String { path }
    public init(path: String, size: Int64) { self.path = path; self.size = size }
}

/// Removing the local copy of an iCloud Drive file. The file stays in iCloud.
public enum CloudDownloads {
    public static let minimum: Int64 = 20 * 1024 * 1024

    /// Anything unknown counts as not safe.
    public static func mayRemove(ubiquitous: Bool?, uploaded: Bool?, uploading: Bool?, conflicts: Bool?) -> Bool {
        ubiquitous == true && uploaded == true && uploading == false && conflicts == false
    }

    static func isUploaded(_ path: String) -> Bool {
        let keys: Set<URLResourceKey> = [.isUbiquitousItemKey, .ubiquitousItemIsUploadedKey,
                                         .ubiquitousItemIsUploadingKey, .ubiquitousItemHasUnresolvedConflictsKey]
        guard let v = try? URL(fileURLWithPath: path).resourceValues(forKeys: keys) else { return false }
        return mayRemove(ubiquitous: v.isUbiquitousItem, uploaded: v.ubiquitousItemIsUploaded,
                         uploading: v.ubiquitousItemIsUploading, conflicts: v.ubiquitousItemHasUnresolvedConflicts)
    }

    public static func root(home: String = NSHomeDirectory()) -> String { home + "/Library/Mobile Documents" }

    /// Downloaded, fully uploaded files. `excluded` should not contain the iCloud root itself.
    public static func find(home: String = NSHomeDirectory(), excluded: Exclusions, cancelled: () -> Bool = { false }) -> [CloudFile] {
        var found: [CloudFile] = []
        FileSearch.walk([root(home: home)], minimum: minimum, excluded: excluded, cancelled: cancelled) { path, st in
            let onDisk = Int64(st.st_blocks) * 512
            if onDisk > 0, isUploaded(path) { found.append(CloudFile(path: path, size: onDisk)) }
        }
        return found.sorted { $0.size > $1.size }
    }

    public static func remove(_ file: CloudFile, cleaner: Cleaner, source: String) throws {
        try cleaner.recorded(.offloaded, file.path, size: file.size, source: source) {
            // Checked again: it may have changed since the search.
            guard file.path.hasPrefix(root(home: cleaner.rules.home) + "/"), isUploaded(file.path) else {
                throw CleanError("iCloud does not report this file as fully uploaded.")
            }
            try FileManager.default.evictUbiquitousItem(at: URL(fileURLWithPath: file.path))
        }
    }
}

public enum Installers {
    static let endings: Set<String> = ["dmg", "pkg", "xip", "iso"]

    /// An archive with a folder of the same name beside it. A good sign it was unpacked, not proof.
    static func unpacked(_ path: String) -> Bool {
        let lower = path.lowercased()
        guard let ending = [".zip", ".tar.gz", ".tgz", ".tar", ".7z", ".rar"].first(where: { lower.hasSuffix($0) }) else { return false }
        var isFolder: ObjCBool = false
        return FileManager.default.fileExists(atPath: String(path.dropLast(ending.count)), isDirectory: &isFolder) && isFolder.boolValue
    }

    public static func find(home: String = NSHomeDirectory(), excluded: Exclusions = Exclusions(),
                            cancelled: () -> Bool = { false }) -> [FileEntry] {
        var found: [FileEntry] = []
        FileSearch.walk([home + "/Downloads", home + "/Desktop"], minimum: 1_000_000, excluded: excluded, cancelled: cancelled) { path, st in
            let installer = endings.contains((path as NSString).pathExtension.lowercased())
            guard installer || unpacked(path) else { return }
            found.append(FileEntry(path: path, size: Int64(st.st_blocks) * 512,
                                   date: Date(timeIntervalSince1970: TimeInterval(st.st_mtimespec.tv_sec)),
                                   dateKind: installer ? "Changed" : "A folder with the same name is next to it; changed"))
        }
        return found.sorted { $0.size > $1.size }
    }
}
