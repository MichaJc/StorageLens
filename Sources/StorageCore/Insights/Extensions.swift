import Foundation

/// The Spotlight keyboard shortcut as saved in Keyboard settings. Read only.
public enum SearchShortcut {
    /// `hotkeys` is the AppleSymbolicHotKeys dictionary. Entry 64 is Spotlight search; no entry means the default.
    public static func row(_ hotkeys: [String: Any]?) -> Insight {
        let settings = "x-apple.systempreferences:com.apple.Keyboard-Settings.extension"
        func make(_ value: String, _ status: Insight.Status, _ note: String = "") -> Insight {
            Insight("Search keyboard shortcut", value, note: note, status: status, settings: settings)
        }
        guard let hotkeys else { return make("Could not read", .unknown) }
        guard let entry = hotkeys["64"] as? [String: Any] else {
            return make("Not changed (⌘Space)", .info, "No change is saved. This only shows the Keyboard setting, not whether the key press works.")
        }
        if (entry["enabled"] as? Bool) == false {
            return make("Turned off", .warning, "Keyboard > Keyboard Shortcuts > Spotlight turns it on again.")
        }
        let parameters = ((entry["value"] as? [String: Any])?["parameters"] as? [Any])?.compactMap { ($0 as? NSNumber)?.intValue } ?? []
        if parameters.count == 3, parameters[1] != 49 || parameters[2] != 1_048_576 {
            return make("Changed from ⌘Space", .info, "Another key combination is set.")
        }
        return make("On (⌘Space)", .info, "This only shows the Keyboard setting, not whether the key press works.")
    }

    public static func check() -> Insight {
        row(UserDefaults(suiteName: "com.apple.symbolichotkeys")?.dictionary(forKey: "AppleSymbolicHotKeys"))
    }
}

/// Drivers and network filters that apps have added to macOS.
public enum SystemExtensions {
    public static func rows(_ output: String) -> [Insight] {
        output.split(separator: "\n").compactMap { line in
            let fields = line.components(separatedBy: "\t")
            guard fields.count >= 6, fields[2] != "teamID" else { return nil }
            let state = fields[5].trimmingCharacters(in: CharacterSet(charactersIn: "[] "))
            let waiting = state.contains("waiting")
            return Insight(fields[4], state,
                           note: fields[3] + (waiting ? ". Waiting for your approval; if you no longer use its app, uninstall it with the maker's uninstaller." : ""),
                           status: waiting ? .info : state.contains("enabled") ? .good : .info,
                           settings: "x-apple.systempreferences:com.apple.LoginItems-Settings.extension")
        }
    }

    public static func check() -> InsightSection {
        guard let output = Probe.read("/usr/bin/systemextensionsctl", ["list"]) else {
            return InsightSection("System extensions", [Insight("Could not read", status: .unknown)])
        }
        let found = rows(output)
        return InsightSection("System extensions", found.isEmpty ? [Insight("None installed", status: .good)] : found)
    }
}
