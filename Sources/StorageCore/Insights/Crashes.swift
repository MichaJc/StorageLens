import Foundation

/// Summarises the reports macOS already writes about crashes, freezes-of-memory and heavy use.
public enum Crashes {
    public enum Kind: String {
        case crash = "Crashed"
        case panic = "Mac restarted unexpectedly"
        case memory = "Memory ran out"
        case cpu = "Used a lot of processor time"
        case writes = "Wrote a lot to disk"
        case wakeups = "Woke the processor very often"
    }

    public struct Report {
        public let app: String
        public let kind: Kind
        public let date: Date
        public let path: String
        /// Part of macOS or made by Apple.
        public var apple = false
    }

    /// Reads only the start of a report. Returns nil for kinds that do not matter.
    public static func parse(fileName: String, head: String, date: Date, path: String) -> Report? {
        if fileName.hasSuffix(".diag") {
            func field(_ name: String) -> String? {
                head.split(separator: "\n").first { $0.hasPrefix(name + ":") }?
                    .dropFirst(name.count + 1).trimmingCharacters(in: .whitespaces)
            }
            guard let app = field("Command"), let event = field("Event")?.lowercased() else { return nil }
            let kind: Kind? = event.contains("cpu") ? .cpu : event.contains("disk") ? .writes : event.contains("wakeup") ? .wakeups : nil
            // These reports often omit "Is First Party", so the program's location counts too.
            let binary = field("Path") ?? ""
            let apple = field("Is First Party")?.lowercased() == "yes"
                || (["/System/", "/usr/", "/sbin/", "/bin/"].contains { binary.hasPrefix($0) } && !binary.hasPrefix("/usr/local/"))
            return kind.map { Report(app: app, kind: $0, date: date, path: path, apple: apple) }
        }
        if fileName.hasSuffix(".panic") || fileName.lowercased().hasPrefix("panic") {
            return Report(app: "macOS", kind: .panic, date: date, path: path)
        }
        guard fileName.hasSuffix(".ips"), let first = head.split(separator: "\n").first,
              let header = (try? JSONSerialization.jsonObject(with: Data(first.utf8))) as? [String: Any] else { return nil }
        let type = header["bug_type"] as? String ?? ""
        if type == "298" { return Report(app: "macOS", kind: .memory, date: date, path: path) }
        if type == "210" { return Report(app: "macOS", kind: .panic, date: date, path: path) }
        // "is_simulated" marks problems the app survived.
        guard type == "309" || type == "109", (header["is_simulated"] as? Int ?? 0) == 0,
              let app = header["app_name"] as? String ?? header["name"] as? String else { return nil }
        return Report(app: app, kind: .crash, date: date, path: path, apple: header["is_first_party"] as? Int == 1)
    }

    public static func read(folders: [String], since: Date) -> (reports: [Report], unreadable: Int) {
        var reports: [Report] = []
        var unreadable = 0
        let fm = FileManager.default
        for folder in folders {
            guard fm.fileExists(atPath: folder) else { continue }
            guard let names = try? fm.contentsOfDirectory(atPath: folder) else { unreadable += 1; continue }
            for name in names + ((try? fm.contentsOfDirectory(atPath: folder + "/Retired"))?.map { "Retired/" + $0 } ?? []) {
                let path = folder + "/" + name
                guard let attributes = try? fm.attributesOfItem(atPath: path),
                      let date = attributes[.modificationDate] as? Date, date >= since,
                      attributes[.type] as? FileAttributeType == .typeRegular,
                      let handle = FileHandle(forReadingAtPath: path) else { continue }
                let head = String(decoding: (try? handle.read(upToCount: 8192)) ?? Data(), as: UTF8.self)
                try? handle.close()
                if let report = parse(fileName: (name as NSString).lastPathComponent, head: head, date: date, path: path) {
                    reports.append(report)
                }
            }
        }
        return (reports, unreadable)
    }

    public static func sections(_ reports: [Report], unreadable: Int, days: Int) -> [InsightSection] {
        let groups = Dictionary(grouping: reports) { $0.app + "|" + $0.kind.rawValue }.values.map { list in
            list.sorted { $0.date > $1.date }
        }.sorted { ($0.count, $0[0].date) > ($1.count, $1[0].date) }
        func rows(_ kinds: [Kind]) -> [Insight] {
            let matching = groups.filter { kinds.contains($0[0].kind) }
            if matching.isEmpty { return [Insight("Nothing reported", status: .good)] }
            return matching.map { list in
                let newest = list[0]
                // Nothing the user can fix in an Apple program, so it is not flagged.
                let serious = newest.kind == .panic || (list.count >= 3 && !newest.apple)
                return Insight(newest.app, "\(newest.kind.rawValue) × \(list.count)",
                               note: "Latest \(newest.date.formatted(date: .abbreviated, time: .shortened))"
                                   + (newest.apple ? ". Part of macOS; updates are the fix." : ""),
                               status: serious ? .warning : .info, path: newest.path)
            }
        }
        var sections = [
            InsightSection("Crashes and restarts, last \(days) days", rows([.crash, .panic])),
            InsightSection("Memory pressure (macOS had to close programs)", rows([.memory])),
            InsightSection("Heavy use macOS noticed", rows([.cpu, .writes, .wakeups])),
        ]
        if unreadable > 0 {
            sections.append(InsightSection("Incomplete", [Insight("\(unreadable) report folder(s) could not be read", status: .unknown)]))
        }
        return sections
    }

    public static func check(home: String = NSHomeDirectory(), days: Int = 30) -> [InsightSection] {
        let found = read(folders: [home + "/Library/Logs/DiagnosticReports", "/Library/Logs/DiagnosticReports"],
                         since: Date().addingTimeInterval(-Double(days) * 86_400))
        return sections(found.reports, unreadable: found.unreadable, days: days)
    }
}
