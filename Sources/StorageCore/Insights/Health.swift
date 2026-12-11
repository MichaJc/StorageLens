import Foundation

public enum Health {
    public static func battery(_ ioreg: String?) -> [Insight] {
        guard let text = ioreg, let design = Probe.number("DesignCapacity", in: text), design > 0,
              let now = Probe.number("AppleRawMaxCapacity", in: text) ?? Probe.number("NominalChargeCapacity", in: text) else {
            return [Insight("No battery information", note: "Normal on a desktop Mac.", status: .unknown)]
        }
        let percent = now * 100 / design
        var rows = [Insight("Capacity compared with new", "\(percent)%",
                            note: "\(now) of \(design) mAh as the battery reports it. System Settings may show a different, smoothed figure.",
                            status: percent < 80 ? .warning : .good, settings: "x-apple.systempreferences:com.apple.Battery-Settings.extension")]
        if let cycles = Probe.number("CycleCount", in: text) {
            rows.append(Insight("Charge cycles", "\(cycles)", note: "Apple rates most recent MacBooks for about 1000.",
                                status: cycles > 1000 ? .warning : .good))
        }
        return rows
    }

    /// A switch that should be on, judged from a tool's answer.
    static func toggle(_ title: String, _ output: String?, on: String, off: String, note: String, settings: String? = nil) -> Insight {
        let text = output?.lowercased() ?? ""
        if text.contains(off.lowercased()) { return Insight(title, "Off", note: note, status: .warning, settings: settings) }
        if text.contains(on.lowercased()) { return Insight(title, "On", note: note, status: .good, settings: settings) }
        return Insight(title, "Unknown", note: note, status: .unknown, settings: settings)
    }

    public static func protection(filevault: String?, sip: String?, gatekeeper: String?, firewall: String?, updates: String?) -> [Insight] {
        let security = "x-apple.systempreferences:com.apple.preference.security"
        return [
            toggle("FileVault disk encryption", filevault, on: "filevault is on", off: "filevault is off",
                   note: "Protects your files if the Mac is lost.", settings: security),
            toggle("System Integrity Protection", sip, on: "status: enabled", off: "status: disabled",
                   note: "Stops software from changing macOS."),
            toggle("Gatekeeper app checking", gatekeeper, on: "assessments enabled", off: "assessments disabled",
                   note: "Checks apps before they run.", settings: security),
            toggle("Firewall", firewall, on: "firewall is enabled", off: "firewall is disabled",
                   note: "Limits incoming connections.", settings: "x-apple.systempreferences:com.apple.Network-Settings.extension?Firewall"),
            toggle("Automatic update checks", updates, on: "turned on", off: "turned off",
                   note: "Security fixes arrive through updates.", settings: "x-apple.systempreferences:com.apple.Software-Update-Settings.extension"),
        ]
    }

    /// Newest backup date in the Time Machine preferences, if readable.
    public static func lastBackup(preferences: [String: Any]?) -> Date? {
        let destinations = preferences?["Destinations"] as? [[String: Any]] ?? []
        return destinations.flatMap { $0["SnapshotDates"] as? [Date] ?? [] }.max()
    }

    public static func backup(destinations: String?, preferences: [String: Any]?, now: Date = Date()) -> Insight {
        let settings = "x-apple.systempreferences:com.apple.Time-Machine-Settings.extension"
        guard let destinations else { return Insight("Time Machine", "Unknown", status: .unknown, settings: settings) }
        let names = destinations.split(separator: "\n").filter { $0.hasPrefix("Name") }
            .compactMap { $0.split(separator: ":", maxSplits: 1).last.map { $0.trimmingCharacters(in: .whitespaces) } }
        if names.isEmpty {
            return Insight("Time Machine", "Not set up", note: "Without a backup, a lost or broken Mac means lost files.",
                           status: .warning, settings: settings)
        }
        let disk = names.joined(separator: ", ")
        guard let date = lastBackup(preferences: preferences) else {
            return Insight("Time Machine to \(disk)", "Last backup unknown", note: "Check the date in Time Machine settings.",
                           status: .unknown, settings: settings)
        }
        let days = Int(now.timeIntervalSince(date) / 86_400)
        return Insight("Time Machine to \(disk)", days == 0 ? "Backed up today" : "\(days) day(s) ago",
                       note: days > 7 ? "Connect the backup disk and let it finish." : "",
                       status: days > 7 ? .warning : .good, settings: settings)
    }

    public static func running(volume: VolumeInfo, smart: String?, thermal: ProcessInfo.ThermalState) -> [Insight] {
        var rows: [Insight] = []
        let status = smart?.split(separator: "\n").first { $0.contains("SMART Status") }?
            .split(separator: ":").last.map { $0.trimmingCharacters(in: .whitespaces) }
        rows.append(Insight("Internal disk self-check (SMART)", status ?? "Unknown",
                            note: "A basic pass or fail from the drive; it does not show wear.",
                            status: status == nil ? .unknown : status == "Verified" ? .good : .warning))
        if volume.total > 0 {
            let percent = Int(volume.free * 100 / volume.total)
            rows.append(Insight("Free space", "\(formatBytes(volume.free)) (\(percent)%)",
                                note: "macOS slows down and updates fail when the disk is nearly full.",
                                status: percent < 10 ? .warning : .good))
        }
        let days = Int(volume.uptime / 86_400)
        rows.append(Insight("Running since last restart", "\(days) day(s)", note: volume.restartAdvice ?? "",
                            status: volume.restartAdvice == nil ? .good : .warning))
        rows.append(Insight("Swap files", formatBytes(volume.swapFiles), note: "Large values mean memory has been short.",
                            status: volume.swapFiles > 4_000_000_000 ? .warning : .good))
        let heat: (String, Insight.Status) = switch thermal {
        case .nominal: ("Normal", .good)
        case .fair: ("Slightly warm", .info)
        case .serious: ("Hot, slowing down", .warning)
        case .critical: ("Very hot", .warning)
        @unknown default: ("Unknown", .unknown)
        }
        rows.append(Insight("Temperature pressure", heat.0, status: heat.1))
        return rows
    }

    /// What macOS recorded at its last update check. Nothing is asked of Apple here.
    public static func pendingUpdates(_ preferences: [String: Any]?) -> Insight {
        let settings = "x-apple.systempreferences:com.apple.Software-Update-Settings.extension"
        guard let preferences else { return Insight("macOS updates", "Could not read", status: .unknown, settings: settings) }
        let names = (preferences["RecommendedUpdates"] as? [[String: Any]] ?? []).compactMap { $0["Display Name"] as? String }
        let checked = (preferences["LastSuccessfulDate"] as? Date)
            .map { "Last checked \($0.formatted(date: .abbreviated, time: .omitted))." } ?? ""
        // The saved count can stay above zero after an update is installed, so only named updates count.
        if names.isEmpty { return Insight("macOS updates", "None listed", note: checked, status: .info, settings: settings) }
        return Insight("macOS updates", names.joined(separator: ", "),
                       note: checked + " Open Software Update to see the current state.", status: .info, settings: settings)
    }

    public static func disk(_ name: String, free: Int64, total: Int64, path: String) -> Insight {
        let full = free < total / 10
        return Insight(name, "\(formatBytes(free)) free of \(formatBytes(total))",
                       note: full ? "Nearly full." : "", status: full ? .warning : .good, path: path)
    }

    /// Connected drives you can write to. Disk images and read-only volumes are left out.
    static func otherDisks() -> [Insight] {
        let keys: Set<URLResourceKey> = [.volumeNameKey, .volumeTotalCapacityKey, .volumeAvailableCapacityKey, .volumeIsReadOnlyKey]
        return (FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: Array(keys), options: [.skipHiddenVolumes]) ?? [])
            .compactMap { url in
                guard url.path.hasPrefix("/Volumes/"), let v = try? url.resourceValues(forKeys: keys), v.volumeIsReadOnly == false,
                      let total = v.volumeTotalCapacity, total > 0, let free = v.volumeAvailableCapacity else { return nil }
                return disk(v.volumeName ?? url.lastPathComponent, free: Int64(free), total: Int64(total), path: url.path)
            }
    }

    public static func check() -> [InsightSection] {
        let others = otherDisks()
        return basics() + (others.isEmpty ? [] : [InsightSection("Other connected disks", others)])
    }

    static func basics() -> [InsightSection] {
        let preferences = NSDictionary(contentsOfFile: "/Library/Preferences/com.apple.TimeMachine.plist") as? [String: Any]
        return [
            InsightSection("This Mac right now", running(volume: .current(),
                                                          smart: Probe.read("/usr/sbin/diskutil", ["info", "/"]),
                                                          thermal: ProcessInfo.processInfo.thermalState)),
            InsightSection("Battery", battery(Probe.read("/usr/sbin/ioreg", ["-rn", "AppleSmartBattery"]))),
            InsightSection("Backup", [backup(destinations: Probe.read("/usr/bin/tmutil", ["destinationinfo"], allowFailure: true),
                                             preferences: preferences)]),
            InsightSection("Protection", protection(
                filevault: Probe.read("/usr/bin/fdesetup", ["status"], allowFailure: true),
                sip: Probe.read("/usr/bin/csrutil", ["status"], allowFailure: true),
                gatekeeper: Probe.read("/usr/sbin/spctl", ["--status"], allowFailure: true),
                firewall: Probe.read("/usr/libexec/ApplicationFirewall/socketfilterfw", ["--getglobalstate"], allowFailure: true),
                updates: Probe.read("/usr/sbin/softwareupdate", ["--schedule"], allowFailure: true))
                + [pendingUpdates(NSDictionary(contentsOfFile: "/Library/Preferences/com.apple.SoftwareUpdate.plist") as? [String: Any])]),
        ]
    }
}
