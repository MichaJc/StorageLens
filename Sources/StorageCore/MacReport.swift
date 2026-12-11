import Foundation

/// A plain-text summary of this Mac to keep or to show someone who is helping.
/// Only titles and values: no file lists, notes or backup disk names.
public enum MacReport {
    public static func text(_ sections: [InsightSection], system: String, builder: AdvicePrompt, computerNames: [String]) -> String {
        let body = sections.map { section in
            "## \(section.title)\n" + section.rows.map { row in
                let title = row.title.hasPrefix("Time Machine") ? "Time Machine backup" : row.title
                return "- \(title)\(row.value.isEmpty ? "" : ": " + row.value)\(row.status == .warning ? "  (!)" : "")"
            }.joined(separator: "\n")
        }.joined(separator: "\n\n")
        return "# Mac report\n\n\(system)\n\n" + builder.scrub(body, computerNames: computerNames) + "\n"
    }

    /// Runs the read-only checks. Takes some seconds.
    public static func make(rules: Rulebook = Rulebook()) -> String {
        let model = Probe.read("/usr/sbin/sysctl", ["-n", "hw.model"])?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "Mac"
        let volume = VolumeInfo.current()
        let system = "\(model), macOS \(ProcessInfo.processInfo.operatingSystemVersionString)\n"
            + "\(formatBytes(volume.free)) free of \(formatBytes(volume.total))"
        let names = [Host.current().localizedName, ProcessInfo.processInfo.hostName.components(separatedBy: ".").first].compactMap { $0 }
        // Disk names are personal, so connected disks stay out of the report.
        return text(Health.check().filter { $0.title != "Other connected disks" } + SlowCheck.check() + Crashes.check() + SpotlightStatus.check(),
                    system: system, builder: AdvicePrompt(rules: rules), computerNames: names)
    }
}
