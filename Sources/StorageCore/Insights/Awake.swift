import Foundation

/// What keeps the Mac awake, and which programs talk to the network.
public enum Awake {
    public struct Holder: Equatable {
        public let process: String
        public let kind: String
        public let reason: String
        public init(process: String, kind: String, reason: String) {
            self.process = process
            self.kind = kind
            self.reason = reason
        }
    }

    /// Programs holding a sleep assertion, from `pmset -g assertions`.
    public static func holders(_ text: String) -> [Holder] {
        let pattern = try! NSRegularExpression(pattern: #"pid \d+\((.+?)\): \[0x[0-9a-f]+\] [0-9:]+ (\w+) named: "(.*)""#)
        return text.split(separator: "\n").compactMap { line in
            let line = String(line)
            guard let m = pattern.firstMatch(in: line, range: NSRange(line.startIndex..., in: line)) else { return nil }
            func part(_ i: Int) -> String { Range(m.range(at: i), in: line).map { String(line[$0]) } ?? "" }
            // Moving the mouse or typing is not a program keeping the Mac awake.
            guard part(2) != "UserIsActive" else { return nil }
            return Holder(process: part(1), kind: part(2), reason: part(3))
        }
    }

    public struct Socket: Hashable {
        public let process: String
        public let address: String
    }

    /// Parses `lsof -F cn` output: a "c" line names the program for the "n" lines after it.
    public static func sockets(_ text: String) -> [Socket] {
        var process = ""
        var found: [Socket] = []
        for line in text.split(separator: "\n") {
            if line.hasPrefix("c") { process = String(line.dropFirst()) }
            else if line.hasPrefix("n"), !process.isEmpty {
                let socket = Socket(process: process, address: String(line.dropFirst()))
                if !found.contains(socket) { found.append(socket) }
            }
        }
        return found
    }

    /// Reachable from other devices, not just this Mac.
    public static func isOpenToNetwork(_ address: String) -> Bool {
        !(address.hasPrefix("127.") || address.hasPrefix("[::1]") || address.hasPrefix("localhost"))
    }

    /// Parts of macOS that are expected to wait for connections.
    static let known: [String: String] = [
        "ControlCenter": "macOS AirPlay Receiver (System Settings > General > AirDrop & Handoff).",
        "rapportd": "macOS Handoff and Continuity between your Apple devices.",
        "sharingd": "macOS AirDrop and sharing.",
        "remoted": "macOS connection to your other Apple devices.",
    ]

    private static func grouped(_ sockets: [Socket]) -> [(String, [String])] {
        Dictionary(grouping: sockets, by: { $0.process }).map { ($0.key, $0.value.map { $0.address }) }
            .sorted { $0.0.localizedCaseInsensitiveCompare($1.0) == .orderedAscending }
    }

    public static func sections(assertions: String?, listening: String?, connected: String?) -> [InsightSection] {
        let sleep: [Insight]
        if let assertions {
            let list = holders(assertions)
            sleep = list.isEmpty ? [Insight("Nothing is preventing sleep", status: .good)] : list.map {
                let screen = $0.kind.contains("Display")
                return Insight($0.process, screen ? "Keeps the screen on" : "Keeps the Mac awake", note: $0.reason,
                               status: $0.process == "powerd" ? .info : .warning)
            }
        } else {
            sleep = [Insight("Could not read", status: .unknown)]
        }
        let open = grouped(sockets(listening ?? "").filter { isOpenToNetwork($0.address) })
        let local = grouped(sockets(listening ?? "").filter { !isOpenToNetwork($0.address) })
        let outgoing = grouped(sockets(connected ?? ""))
        func rows(_ list: [(String, [String])], _ value: ([String]) -> String, _ status: Insight.Status) -> [Insight] {
            list.isEmpty ? [Insight("None found")] : list.map {
                Insight($0.0, value($0.1), note: $0.1.prefix(4).joined(separator: ", ") + ($0.1.count > 4 ? " …" : ""), status: status)
            }
        }
        let openRows = open.isEmpty ? [Insight("None found")] : open.map { name, addresses in
            Insight(name, "\(addresses.count) port(s)", note: known[name] ?? addresses.prefix(4).joined(separator: ", "),
                    status: known[name] == nil ? .warning : .info)
        }
        return [
            InsightSection("Preventing sleep", sleep),
            InsightSection("Waiting for connections from other devices", openRows),
            InsightSection("Listening on this Mac only", rows(local, { "\($0.count) port(s)" }, .info)),
            InsightSection("Connected right now", rows(outgoing, { "\($0.count) connection(s)" }, .info)),
        ]
    }

    public static func check() -> [InsightSection] {
        sections(assertions: Probe.read("/usr/bin/pmset", ["-g", "assertions"]),
                 // Only programs of your own account are visible without admin rights.
                 listening: Probe.read("/usr/sbin/lsof", ["-nP", "-iTCP", "-sTCP:LISTEN", "-F", "cn"], allowFailure: true),
                 connected: Probe.read("/usr/sbin/lsof", ["-nP", "-iTCP", "-sTCP:ESTABLISHED", "-F", "cn"], allowFailure: true))
            + [WakeHistory.check()]
    }
}
