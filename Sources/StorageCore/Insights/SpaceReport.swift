import Foundation

/// Explains the space a file scan cannot show.
public enum SpaceReport {
    public struct Volume: Equatable {
        public let name: String
        public let role: String
        public let used: Int64
    }

    /// Volumes of the container that holds the Data volume, from `diskutil apfs list -plist`.
    public static func volumes(plist text: String?) -> (volumes: [Volume], capacity: Int64, free: Int64)? {
        guard let containers = Probe.plist(text)?["Containers"] as? [[String: Any]] else { return nil }
        for container in containers {
            let list = (container["Volumes"] as? [[String: Any]] ?? []).map {
                Volume(name: $0["Name"] as? String ?? "?", role: ($0["Roles"] as? [String])?.first ?? "",
                       used: ($0["CapacityInUse"] as? NSNumber)?.int64Value ?? 0)
            }
            guard list.contains(where: { $0.role == "Data" }) else { continue }
            return (list, (container["CapacityCeiling"] as? NSNumber)?.int64Value ?? 0,
                    (container["CapacityFree"] as? NSNumber)?.int64Value ?? 0)
        }
        return nil
    }

    static func explain(role: String) -> (String, String) {
        switch role {
        case "Data": ("Your data and apps", "Everything you and your apps store. The scan breaks this down.")
        case "System": ("macOS itself", "Sealed and read-only. It cannot be cleaned.")
        case "Preboot": ("Startup support", "Needed to start up. Old update files here usually shrink after a restart or the next update.")
        case "Recovery": ("Recovery system", "Used to repair or reinstall macOS.")
        case "VM": ("Swap (virtual memory)", "Memory written to disk. A restart empties it.")
        case "Update": ("Software update staging", "Temporary space for macOS updates.")
        default: ("Other volume", "A separate volume sharing the same space.")
        }
    }

    /// `scanned` is the size a whole-disk scan found, if there was one.
    public static func sections(apfs: String?, scanned: Int64?, unreadable: Int, purgeable: Int64, snapshots: Int) -> [InsightSection] {
        guard let info = volumes(plist: apfs) else {
            return [InsightSection("Disk", [Insight("Could not read the disk layout", status: .unknown)])]
        }
        let parts = info.volumes.sorted { $0.used > $1.used }.map { volume -> Insight in
            let (title, note) = explain(role: volume.role)
            return Insight("\(title) (\(volume.name))", formatBytes(volume.used), note: note)
        }
        let used = info.capacity - info.free
        let counted = info.volumes.reduce(0) { $0 + $1.used }
        var sections = [InsightSection("\(formatBytes(used)) used of \(formatBytes(info.capacity)), by volume",
                                       parts + [Insight("File system bookkeeping", formatBytes(max(0, used - counted)),
                                                        note: "Space APFS itself needs.")])]
        var gap: [Insight] = []
        if let data = info.volumes.first(where: { $0.role == "Data" }), let scanned {
            let missing = data.used - scanned
            gap.append(Insight("Found by your last whole-disk scan", formatBytes(scanned)))
            gap.append(missing > 0
                ? Insight("In the data volume but not found by the scan", formatBytes(missing),
                          note: "Snapshots, excluded and cloud folders, and folders StorageLens may not read.",
                          status: missing > data.used / 10 ? .warning : .info)
                : Insight("The scan found more than the volume uses", formatBytes(-missing),
                          note: "File copies that share space (APFS clones) are counted once per copy."))
            gap.append(Insight("Folders the scan could not read", "\(unreadable)",
                               note: unreadable > 0 ? "Full Disk Access shows more of them. Some need admin rights." : "",
                               settings: unreadable > 0 ? "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles" : nil))
        } else {
            gap.append(Insight("Run a whole-disk scan to see what is not accounted for", status: .unknown))
        }
        gap.append(Insight("Local Time Machine snapshots", "\(snapshots)",
                           note: snapshots > 0 ? "They keep deleted files on disk until macOS or you remove them." : "None, so they use no space."))
        gap.append(Insight("Purgeable", formatBytes(purgeable), note: "macOS frees this by itself when something needs the room."))
        sections.append(InsightSection("Why “System Data” looks big", gap))
        return sections
    }
}
