import CryptoKit
import Foundation

public struct FileEntry: Identifiable, Hashable {
    public let path: String
    public let size: Int64
    public let date: Date
    /// Which date `date` is.
    public let dateKind: String
    public var id: String { path }
}

public struct DuplicateGroup: Identifiable {
    public let files: [FileEntry]
    /// Space freed if every copy but one is removed. APFS clones share blocks and count for little.
    public let reclaimable: Int64
    public var id: String { files.first?.path ?? "" }

    public init(files: [FileEntry], reclaimable: Int64) {
        self.files = files
        self.reclaimable = reclaimable
    }

    /// At least one copy always stays: anything selecting all of them is refused.
    public func mayRemove(_ selection: Set<String>) -> Bool {
        files.contains { !selection.contains($0.path) }
    }

    /// The selected files that can still be removed: a kept copy must exist and nothing may have changed.
    public func removable(_ selection: Set<String>) -> [FileEntry] {
        func unchanged(_ f: FileEntry) -> Bool {
            var st = stat()
            return lstat(f.path, &st) == 0 && Int64(st.st_size) == f.size
                && abs(TimeInterval(st.st_mtimespec.tv_sec) - f.date.timeIntervalSince1970) < 2
        }
        guard files.contains(where: { !selection.contains($0.path) && unchanged($0) }) else { return [] }
        return files.filter { selection.contains($0.path) && unchanged($0) }
    }
}

public enum FileSearch {
    static let packages = [".app", ".photoslibrary", ".musiclibrary", ".tvlibrary", ".pvm", ".utm", ".bundle",
                           ".framework", ".fcpbundle", ".logicx", ".git"]

    public static func defaultRoots(home: String = NSHomeDirectory()) -> [String] {
        ["Desktop", "Documents", "Downloads", "Movies", "Music", "Pictures"].map { home + "/" + $0 }
    }

    /// Regular files at least `minimum` bytes. Skips hidden items, packages, cloud-only files and extra hard links.
    static func walk(_ roots: [String], minimum: Int64, excluded: Exclusions, cancelled: () -> Bool,
                     _ body: (String, stat) -> Void) {
        _ = setiopolicy_np(3, 0, 1)   // never download cloud placeholders
        struct Inode: Hashable { let dev: Int32; let ino: UInt64 }
        var seen = Set<Inode>()
        for root in roots where !excluded.contains(root) {
            guard let c = strdup(root) else { continue }
            defer { free(c) }
            var argv: [UnsafeMutablePointer<CChar>?] = [c, nil]
            guard let stream = fts_open(&argv, FTS_PHYSICAL | FTS_XDEV | FTS_NOCHDIR, nil) else { continue }
            defer { fts_close(stream) }
            while let e = fts_read(stream) {
                if cancelled() { return }
                let info = Int32(e.pointee.fts_info)
                guard let st = e.pointee.fts_statp?.pointee else { continue }
                let path = String(cString: e.pointee.fts_path)
                let name = (path as NSString).lastPathComponent.lowercased()
                let cloudOnly = st.st_flags & 0x4000_0000 != 0
                if info == FTS_D {
                    if e.pointee.fts_level > 0, cloudOnly || name.hasPrefix(".") || name == "node_modules"
                        || packages.contains(where: { name.hasSuffix($0) }) || excluded.contains(path) {
                        fts_set(stream, e, FTS_SKIP)
                    }
                } else if info == FTS_F, !cloudOnly, !name.hasPrefix("."), Int64(st.st_size) >= minimum,
                          !excluded.contains(path), seen.insert(Inode(dev: st.st_dev, ino: st.st_ino)).inserted {
                    body(path, st)
                }
            }
        }
    }

    private static func entry(_ path: String, _ st: stat) -> FileEntry {
        FileEntry(path: path, size: Int64(st.st_size),
                  date: Date(timeIntervalSince1970: TimeInterval(st.st_mtimespec.tv_sec)), dateKind: "changed")
    }

    /// Large files neither opened (per Spotlight) nor changed for `months`.
    public static func old(_ roots: [String], months: Int, minimum: Int64 = 50_000_000,
                           excluded: Exclusions = Exclusions(), cancelled: () -> Bool = { false }) -> [FileEntry] {
        let limit = Calendar.current.date(byAdding: .month, value: -months, to: Date())!
        var result: [FileEntry] = []
        walk(roots, minimum: minimum, excluded: excluded, cancelled: cancelled) { path, st in
            var file = entry(path, st)
            guard file.date < limit else { return }
            if let item = MDItemCreate(nil, path as CFString),
               let used = MDItemCopyAttribute(item, kMDItemLastUsedDate) as? Date, used > file.date {
                file = FileEntry(path: path, size: file.size, date: used, dateKind: "opened")
            }
            if file.date < limit { result.append(file) }
        }
        return result.sorted { $0.size > $1.size }
    }

    private static func hash(_ path: String, whole: Bool, size: Int64) -> String? {
        guard let handle = FileHandle(forReadingAtPath: path) else { return nil }
        defer { try? handle.close() }
        var hasher = SHA256()
        do {
            if whole {
                while true {
                    let more = try autoreleasepool { () -> Bool in
                        guard let data = try handle.read(upToCount: 1 << 20), !data.isEmpty else { return false }
                        hasher.update(data: data)
                        return true
                    }
                    if !more { break }
                }
            } else {
                hasher.update(data: try handle.read(upToCount: 65_536) ?? Data())
                try handle.seek(toOffset: UInt64(max(0, size - 65_536)))
                hasher.update(data: try handle.read(upToCount: 65_536) ?? Data())
            }
        } catch { return nil }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    /// Bytes only this file uses (APFS), or its allocated size where the system cannot say.
    private static func privateSize(_ path: String) -> Int64 {
        var list = attrlist()
        list.bitmapcount = u_short(ATTR_BIT_MAP_COUNT)
        list.forkattr = attrgroup_t(ATTR_CMNEXT_PRIVATESIZE)
        var buffer = [UInt8](repeating: 0, count: 12)
        if getattrlist(path, &list, &buffer, buffer.count, UInt32(FSOPT_ATTR_CMN_EXTENDED | FSOPT_NOFOLLOW)) == 0 {
            return buffer.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 4, as: Int64.self) }
        }
        var st = stat()
        return lstat(path, &st) == 0 ? Int64(st.st_blocks) * 512 : 0
    }

    /// Reads file contents to compare them. Everything happens on this Mac.
    public static func duplicates(_ roots: [String], minimum: Int64 = 1_000_000, excluded: Exclusions = Exclusions(),
                                  progress: ((String) -> Void)? = nil,
                                  cancelled: () -> Bool = { false }) -> [DuplicateGroup] {
        var bySize: [Int64: [FileEntry]] = [:]
        walk(roots, minimum: minimum, excluded: excluded, cancelled: cancelled) { path, st in
            bySize[Int64(st.st_size), default: []].append(entry(path, st))
        }
        let candidates = bySize.values.filter { $0.count > 1 }
        var result: [DuplicateGroup] = []
        for (index, same) in candidates.enumerated() {
            if cancelled() { break }
            progress?("Comparing group \(index + 1) of \(candidates.count)")
            let rough = Dictionary(grouping: same) { hash($0.path, whole: false, size: $0.size) ?? $0.path }
            for part in rough.values where part.count > 1 {
                let exact = Dictionary(grouping: part) { hash($0.path, whole: true, size: $0.size) ?? $0.path }
                for files in exact.values where files.count > 1 {
                    let sorted = files.sorted { $0.path < $1.path }
                    result.append(DuplicateGroup(files: sorted,
                                                 reclaimable: sorted.dropFirst().reduce(0) { $0 + privateSize($1.path) }))
                }
            }
        }
        return result.sorted { $0.reclaimable > $1.reclaimable }
    }
}
