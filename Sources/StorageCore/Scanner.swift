import Foundation

/// One directory, or one large file. Small files and small folders are rolled into `looseSize`.
public final class Node: Identifiable {
    public let name: String
    public let isDirectory: Bool
    public weak var parent: Node?
    public var children: [Node] = []
    public var size: Int64 = 0
    public var looseSize: Int64 = 0
    public var modified: Date?

    public init(name: String, isDirectory: Bool, parent: Node?) {
        self.name = name
        self.isDirectory = isDirectory
        self.parent = parent
    }

    public var id: ObjectIdentifier { ObjectIdentifier(self) }

    /// The root node's name is its full path.
    public var path: String {
        guard let parent else { return name }
        let p = parent.path
        return p.hasSuffix("/") ? p + name : p + "/" + name
    }
}

public struct ScanResult {
    public let root: Node
    public let inaccessible: [String]
    public let fileCount: Int
}

/// Read-only: only lstat and directory listings, never opens file contents, never follows symlinks.
public enum Scanner {
    public static let keepFile: Int64 = 10 * 1024 * 1024
    public static let keepDirectory: Int64 = 1024 * 1024

    /// Cloud-only items (SF_DATALESS) take no local space and are not entered.
    public static func scan(_ rootPath: String,
                            excluding: Exclusions = Exclusions(),
                            progress: ((Int, String) -> Void)? = nil,
                            cancelled: () -> Bool = { false }) -> ScanResult? {
        // Do not download iCloud placeholder files just because we listed them.
        // (IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES, IOPOL_SCOPE_PROCESS, OFF)
        _ = setiopolicy_np(3, 0, 1)

        guard let cPath = strdup(rootPath) else { return nil }
        defer { free(cPath) }
        var argv: [UnsafeMutablePointer<CChar>?] = [cPath, nil]
        guard let stream = fts_open(&argv, FTS_PHYSICAL | FTS_XDEV | FTS_NOCHDIR, nil) else { return nil }
        defer { fts_close(stream) }

        struct Inode: Hashable { let dev: Int32; let ino: UInt64 }
        var seen = Set<Inode>()
        var stack: [Node] = []
        var root: Node?
        var inaccessible: [String] = []
        var files = 0

        while let entry = fts_read(stream) {
            let info = Int32(entry.pointee.fts_info)
            let path = { String(cString: entry.pointee.fts_path) }
            let name = { () -> String in
                let p = path()
                return stack.isEmpty ? p : (p as NSString).lastPathComponent
            }
            let st = entry.pointee.fts_statp
            let bytes = { Int64(st?.pointee.st_blocks ?? 0) * 512 }

            switch info {
            case FTS_D:
                let cloudOnly = (st?.pointee.st_flags ?? 0) & 0x4000_0000 != 0
                if root != nil && (cloudOnly || excluding.contains(path())) {
                    entry.pointee.fts_number = 1
                    fts_set(stream, entry, FTS_SKIP)
                    break
                }
                let node = Node(name: name(), isDirectory: true, parent: stack.last)
                node.looseSize = bytes()
                node.size = node.looseSize
                if let m = st?.pointee.st_mtimespec.tv_sec { node.modified = Date(timeIntervalSince1970: TimeInterval(m)) }
                if root == nil { root = node }
                stack.append(node)
            case FTS_DP, FTS_DNR:
                if entry.pointee.fts_number == 1 { break }
                if info == FTS_DNR { inaccessible.append(path()) }
                guard let node = stack.popLast() else { break }
                if let parent = stack.last {
                    parent.size += node.size
                    if node.size >= keepDirectory { parent.children.append(node) }
                    else { parent.looseSize += node.size }
                }
                node.children.sort { $0.size > $1.size }
            case FTS_ERR, FTS_NS:
                inaccessible.append(path())
            case FTS_DC, FTS_DOT:
                break
            default:
                files += 1
                if files % 20_000 == 0 {
                    progress?(files, path())
                    if cancelled() { return nil }
                }
                if let s = st?.pointee, s.st_nlink > 1,
                   !seen.insert(Inode(dev: s.st_dev, ino: s.st_ino)).inserted { break }
                let size = bytes()
                guard let parent = stack.last else { break }
                parent.size += size
                if size >= keepFile {
                    let node = Node(name: name(), isDirectory: false, parent: parent)
                    node.size = size
                    if let m = st?.pointee.st_mtimespec.tv_sec { node.modified = Date(timeIntervalSince1970: TimeInterval(m)) }
                    parent.children.append(node)
                } else {
                    parent.looseSize += size
                }
            }
        }
        guard let root else { return nil }
        return ScanResult(root: root, inaccessible: inaccessible, fileCount: files)
    }
}
