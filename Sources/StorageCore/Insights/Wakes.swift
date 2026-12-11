import Foundation

/// Why the Mac woke up, from the power log macOS keeps. Read only.
public enum WakeHistory {
    static func cause(_ line: String) -> String {
        let t = line.lowercased()
        if t.contains("lid") { return "Lid opened" }
        if t.contains("pwrbtn") { return "Power button" }
        if t.contains("rtc/") || t.contains("sleepservice") || t.contains("maintenance") { return "Scheduled by macOS for background work" }
        if t.contains("bluetooth") || t.contains(" bt.") { return "Bluetooth device" }
        if t.contains("useractivity") { return "You (keyboard, trackpad or a device)" }
        if t.contains("wlan") || t.contains("wifi") || t.contains("enet") { return "Network" }
        if t.contains("usb") { return "USB device" }
        return "Other hardware signal"
    }

    /// `log` is `pmset -g log`. Full wakes switch the screen on; "dark" wakes run quietly with it off.
    public static func section(_ log: String, now: Date = Date(), hours: Int = 24) -> InsightSection {
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.dateFormat = "yyyy-MM-dd HH:mm:ss Z"
        let since = now.addingTimeInterval(-Double(hours) * 3600)
        var counts: [String: (full: Int, dark: Int)] = [:]
        for line in log.split(separator: "\n") {
            let fields = line.split(separator: " ", maxSplits: 4, omittingEmptySubsequences: true)
            // "Wake Requests" lines are plans, not wake-ups.
            guard fields.count == 5, fields[3] == "Wake" || fields[3] == "DarkWake", !fields[4].hasPrefix("Requests"),
                  let date = format.date(from: fields[0...2].joined(separator: " ")), date >= since else { continue }
            if fields[3] == "Wake" { counts[cause(String(fields[4])), default: (0, 0)].full += 1 }
            else { counts[cause(String(fields[4])), default: (0, 0)].dark += 1 }
        }
        let rows = counts.sorted { ($0.value.full + $0.value.dark, $1.key) > ($1.value.full + $1.value.dark, $0.key) }.map { name, n in
            Insight(name, "\(n.full + n.dark) time(s)", note: "\(n.full) with the screen on, \(n.dark) quietly in the background.")
        }
        return InsightSection("Why it woke, last \(hours) hours", rows.isEmpty ? [Insight("No wake-ups logged", status: .good)] : rows)
    }

    public static func check() -> InsightSection {
        guard let log = Probe.read("/usr/bin/pmset", ["-g", "log"]) else {
            return InsightSection("Why it woke", [Insight("Could not read", status: .unknown)])
        }
        return section(log)
    }
}
