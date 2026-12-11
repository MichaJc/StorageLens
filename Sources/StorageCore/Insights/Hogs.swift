import Foundation

/// Large things that hide in places people rarely look. Report only.
public enum Hogs {
    struct Spot {
        let title: String
        let path: String          // "~/" = home
        let advice: String
        var children = false      // list what is inside one by one
    }

    static let spots: [Spot] = [
        Spot(title: "Docker virtual disk", path: "~/Library/Containers/com.docker.docker/Data/vms",
             advice: "Use `docker system prune`, then Docker Desktop > Settings > Resources to give space back. Never delete the file."),
        Spot(title: "iPhone and iPad backups", path: "~/Library/Application Support/MobileSync/Backup", advice:
             "Remove old ones in Finder: select the device > Manage Backups. A backup may be the only copy.", children: true),
        Spot(title: "Messages attachments", path: "~/Library/Messages/Attachments",
             advice: "System Settings > General > Storage > Messages lets you review large ones."),
        Spot(title: "Mail", path: "~/Library/Mail", advice: "In Mail: delete large messages, then Mailbox > Erase Deleted Items."),
        Spot(title: "Attachments opened from Mail", path: "~/Library/Containers/com.apple.mail/Data/Library/Mail Downloads",
             advice: "Copies made when you opened attachments. Check, then remove what you saved elsewhere."),
        Spot(title: "WhatsApp media", path: "~/Library/Group Containers/group.net.whatsapp.WhatsApp.shared",
             advice: "Clean up inside WhatsApp: Settings > Storage."),
        Spot(title: "Photos libraries", path: "~/Pictures",
             advice: "In Photos you can remove duplicates and turn on Optimise Mac Storage.", children: true),
        Spot(title: "Simulator devices", path: "~/Library/Developer/CoreSimulator/Devices",
             advice: "`xcrun simctl delete unavailable`, or Xcode > Settings > Components."),
        Spot(title: "Simulator system images", path: "/Library/Developer/CoreSimulator", advice: "Xcode > Settings > Components."),
        Spot(title: "Xcode device support", path: "~/Library/Developer/Xcode/iOS DeviceSupport",
             advice: "Re-created when you connect the device again."),
        Spot(title: "Xcode archives", path: "~/Library/Developer/Xcode/Archives", advice: "Keep those of apps you still ship."),
        Spot(title: "iPhone software update files", path: "~/Library/iTunes/iPhone Software Updates", advice: "Downloaded again if needed."),
        Spot(title: "Adobe media cache", path: "~/Library/Application Support/Adobe/Common",
             advice: "Premiere or After Effects > Settings > Media Cache > Delete."),
        Spot(title: "Spotify offline cache", path: "~/Library/Application Support/Spotify/PersistentCache",
             advice: "Spotify > Settings > Storage."),
        Spot(title: "Steam games", path: "~/Library/Application Support/Steam", advice: "Uninstall games inside Steam."),
        Spot(title: "GarageBand and Logic sounds", path: "/Library/Application Support/GarageBand",
             advice: "Manage the sound library inside GarageBand or Logic."),
        Spot(title: "Apple Loops", path: "/Library/Audio/Apple Loops", advice: "Used by GarageBand and Logic."),
        Spot(title: "Parallels virtual machines", path: "~/Parallels", advice: "In Parallels: Actions or File > Free Up Disk Space. A whole computer with its own files.",
             children: true),
        Spot(title: "Conda environments", path: "~/miniconda3", advice: "`conda clean --all`; `conda env remove` for unused ones."),
        Spot(title: "Trash", path: "~/.Trash", advice: "Empty it in Finder when you are sure."),
    ]

    static func isPersonal(_ title: String) -> Bool {
        ["iPhone and iPad backups", "Messages attachments", "Mail", "Attachments opened from Mail", "WhatsApp media",
         "Photos libraries"].contains { title == $0 || title.hasPrefix($0 + ":") }
    }

    static func exists(_ path: String) -> Bool { FileManager.default.fileExists(atPath: path) }

    /// A name for an iPhone backup folder, from its Info.plist.
    static func backupName(_ folder: String) -> String? {
        guard let info = NSDictionary(contentsOfFile: folder + "/Info.plist"), let name = info["Device Name"] as? String else { return nil }
        guard let date = info["Last Backup Date"] as? Date else { return name }
        return "\(name), \(date.formatted(date: .abbreviated, time: .omitted))"
    }

    /// When a Parallels machine was last used, and whether its disks carry snapshot layers.
    static func virtualMachine(_ path: String) -> String {
        let fm = FileManager.default
        var parts: [String] = []
        if let date = (try? fm.attributesOfItem(atPath: path + "/config.pvs"))?[.modificationDate] as? Date {
            parts.append("Last used about \(date.formatted(date: .abbreviated, time: .omitted)).")
        }
        // A disk is a folder with one data file, plus one more for every snapshot.
        let disks = ((try? fm.contentsOfDirectory(atPath: path)) ?? []).filter { $0.hasSuffix(".hdd") }
        let layers = disks.map { disk in ((try? fm.contentsOfDirectory(atPath: path + "/" + disk)) ?? []).filter { $0.hasSuffix(".hds") }.count }
        if layers.contains(where: { $0 > 1 }) { parts.append("Has snapshots, which take extra space (Parallels: Actions > Manage Snapshots).") }
        else if !layers.isEmpty { parts.append("No snapshots.") }
        return parts.joined(separator: " ")
    }

    public static func find(home: String = NSHomeDirectory(), minimum: Int64 = 100_000_000,
                            cancelled: () -> Bool = { false }) -> [InsightSection] {
        _ = setiopolicy_np(3, 0, 1)
        var found: [(Int64, Insight)] = []
        var unreadable: [Insight] = []
        for spot in spots {
            if cancelled() { break }
            let path = spot.path.hasPrefix("~/") ? home + spot.path.dropFirst() : spot.path
            guard exists(path) else { continue }
            let names: [String]
            do { names = try FileManager.default.contentsOfDirectory(atPath: path) }
            catch {
                unreadable.append(Insight(spot.title, "Cannot read", note: "Needs Full Disk Access or admin rights.",
                                          status: .unknown, path: path))
                continue
            }
            var items: [(String, String)] = [(spot.title, path)]
            if spot.children {
                // In Pictures only the Photos libraries matter.
                items = names.filter { spot.title != "Photos libraries" || $0.hasSuffix(".photoslibrary") }.map { name in
                    let child = path + "/" + name
                    return ("\(spot.title): \(backupName(child) ?? name)", child)
                }
            }
            for (title, itemPath) in items {
                let size = ModelStore.measure(itemPath).size
                if size >= minimum {
                    let extra = itemPath.hasSuffix(".pvm") ? virtualMachine(itemPath) + " " : ""
                    found.append((size, Insight(title, formatBytes(size), note: extra + spot.advice, path: itemPath)))
                }
            }
        }
        for name in (try? FileManager.default.contentsOfDirectory(atPath: "/Applications")) ?? [] where name.hasPrefix("Install macOS") {
            let size = ModelStore.measure("/Applications/" + name).size
            found.append((size, Insight(name, formatBytes(size), note: "Can be downloaded again. Remove it in Finder if you are done.",
                                        path: "/Applications/" + name)))
        }
        let rows = found.sorted { $0.0 > $1.0 }.map { $0.1 }
        var sections = [InsightSection("Largest hidden items (\(formatBytes(found.reduce(0) { $0 + $1.0 })))",
                                       rows.isEmpty ? [Insight("Nothing over \(formatBytes(minimum)) in the known places", status: .good)] : rows)]
        if !unreadable.isEmpty { sections.append(InsightSection("Could not look into", unreadable)) }
        return sections
    }
}
