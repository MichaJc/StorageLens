import Foundation

/// A rebuildable folder inside a project that has not changed for a while.
public struct ProjectArtifact: Identifiable {
    public let path: String
    public let project: String
    /// How to get it back.
    public let rebuild: String
    public let size: Int64
    /// Newest change among the project's own files.
    public let lastChange: Date
    public var id: String { path }
}

public enum Projects {
    /// A folder is offered only when one of its markers sits next to it.
    static let kinds: [String: (markers: [String], rebuild: String)] = [
        "node_modules": (["package.json"], "Run `npm install` (or yarn/pnpm) in the project."),
        "target": (["Cargo.toml"], "Rebuilt by `cargo build`."),
        ".pio": (["platformio.ini"], "Rebuilt by PlatformIO."),
        ".venv": (["pyproject.toml", "requirements.txt"], "Create the environment again and reinstall. Hand-installed packages are lost."),
        "venv": (["pyproject.toml", "requirements.txt"], "Create the environment again and reinstall. Hand-installed packages are lost."),
        ".build": (["Package.swift"], "Rebuilt by `swift build`."),
        ".next": (["package.json"], "Rebuilt by `next build`."),
        "Pods": (["Podfile"], "Run `pod install`."),
        "build": (["CMakeLists.txt", "build.gradle", "build.gradle.kts"], "Rebuilt by the next build."),
    ]

    public static func find(home: String = NSHomeDirectory(), olderThanMonths months: Int, excluded: Exclusions = Exclusions(),
                            now: Date = Date(), cancelled: () -> Bool = { false }) -> [ProjectArtifact] {
        _ = setiopolicy_np(3, 0, 1)
        let limit = Calendar.current.date(byAdding: .month, value: -months, to: now) ?? now
        let fm = FileManager.default
        var results: [ProjectArtifact] = []

        func isDirectory(_ path: String) -> Bool {
            var st = stat()
            return lstat(path, &st) == 0 && st.st_mode & S_IFMT == S_IFDIR && st.st_flags & 0x4000_0000 == 0
        }
        func newest(_ path: String) -> Date {
            var date = Date.distantPast
            let names = (try? fm.contentsOfDirectory(atPath: path)) ?? []
            let set = Set(names)
            for name in names {
                if cancelled() { break }
                // Only real build folders are ignored. A folder merely called "build" may hold the user's work.
                if kinds[name]?.markers.contains(where: set.contains) == true || name == ".git" || name == ".DS_Store" { continue }
                let child = path + "/" + name
                var st = stat()
                guard lstat(child, &st) == 0 else { continue }
                if st.st_mode & S_IFMT == S_IFDIR { date = max(date, newest(child)) }
                else { date = max(date, Date(timeIntervalSince1970: TimeInterval(st.st_mtimespec.tv_sec))) }
            }
            return date
        }
        func search(_ folder: String, depth: Int) {
            if cancelled() || depth > 8 { return }
            let names = (try? fm.contentsOfDirectory(atPath: folder)) ?? []
            let set = Set(names)
            var projectDate: Date?
            for name in names {
                let path = folder + "/" + name
                guard isDirectory(path), !excluded.contains(path) else { continue }
                if let kind = kinds[name], kind.markers.contains(where: set.contains), depth > 0 {
                    // An excluded folder anywhere around or inside keeps it off the list.
                    if excluded.overlaps(path) { continue }
                    if projectDate == nil { projectDate = newest(folder) }
                    if let date = projectDate, date > .distantPast, date < limit {
                        let size = ModelStore.measure(path).size
                        if size >= 1_000_000 {
                            results.append(ProjectArtifact(path: path, project: folder, rebuild: kind.rebuild, size: size, lastChange: date))
                        }
                    }
                } else if !name.hasPrefix("."), name != "node_modules",
                          !(depth == 0 && (name == "Library" || name == "Applications")),
                          !FileSearch.packages.contains(where: { name.lowercased().hasSuffix($0) }) {
                    search(path, depth: depth + 1)
                }
            }
        }
        search(home, depth: 0)
        return results.sorted { $0.size > $1.size }
    }
}
