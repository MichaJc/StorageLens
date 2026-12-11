import Foundation

/// Browser extensions and network settings that adware likes to change. Read only.
public enum Browsers {
    public struct Extension {
        public let browser: String
        public let name: String
        public let id: String
        /// May read and change what is on every web page.
        public let everySite: Bool
        public let extras: [String]
    }

    static let browsers: [(String, String)] = [
        ("Chrome", "Google/Chrome"), ("Edge", "Microsoft Edge"), ("Brave", "BraveSoftware/Brave-Browser"),
        ("Arc", "Arc/User Data"), ("Vivaldi", "Vivaldi"), ("Chromium", "Chromium"),
    ]

    static let sensitive: [String: String] = [
        "history": "browsing history", "cookies": "cookies", "webRequest": "web traffic", "proxy": "proxy settings",
        "nativeMessaging": "programs on your Mac", "management": "other extensions", "downloads": "downloads",
        "clipboardRead": "the clipboard", "debugger": "page debugging",
    ]

    /// Reads one extension's manifest.json. `messages` supplies translated names.
    public static func parse(browser: String, id: String, manifest: Data, messages: Data?) -> Extension? {
        guard let json = (try? JSONSerialization.jsonObject(with: manifest)) as? [String: Any] else { return nil }
        var name = json["name"] as? String ?? id
        if name.hasPrefix("__MSG_"), let messages,
           let table = (try? JSONSerialization.jsonObject(with: messages)) as? [String: Any] {
            let key = name.dropFirst(6).dropLast(2).lowercased()
            let entry = table.first { $0.key.lowercased() == key }?.value as? [String: Any]
            name = entry?["message"] as? String ?? id
        }
        if json["theme"] != nil { return nil }
        let strings = { (key: String) in (json[key] as? [Any] ?? []).compactMap { $0 as? String } }
        let scripts = (json["content_scripts"] as? [[String: Any]] ?? []).flatMap { $0["matches"] as? [String] ?? [] }
        let reach = strings("permissions") + strings("host_permissions") + scripts
        let everySite = reach.contains { $0 == "<all_urls>" || $0 == "*://*/*" || $0 == "http://*/*" || $0 == "https://*/*" }
        let extras = Set(strings("permissions").compactMap { sensitive[$0] }).sorted()
        return Extension(browser: browser, name: name, id: id, everySite: everySite, extras: extras)
    }

    public static func extensions(home: String = NSHomeDirectory()) -> [Extension] {
        let fm = FileManager.default
        func list(_ path: String) -> [String] { ((try? fm.contentsOfDirectory(atPath: path)) ?? []).sorted() }
        var found: [String: Extension] = [:]
        for (browser, folder) in browsers {
            let base = home + "/Library/Application Support/" + folder
            for profile in list(base) where profile == "Default" || profile.hasPrefix("Profile ") {
                let extensions = base + "/" + profile + "/Extensions"
                for id in list(extensions) {
                    guard let version = list(extensions + "/" + id).last(where: { !$0.hasPrefix(".") }) else { continue }
                    let root = "\(extensions)/\(id)/\(version)"
                    guard let manifest = fm.contents(atPath: root + "/manifest.json") else { continue }
                    let messages = ["en", "en_US", "en_GB", "de"].lazy.compactMap {
                        fm.contents(atPath: "\(root)/_locales/\($0)/messages.json")
                    }.first
                    if let e = parse(browser: browser, id: id, manifest: manifest, messages: messages) { found[browser + id] = e }
                }
            }
        }
        return found.values.sorted { ($0.browser, $0.everySite ? 0 : 1, $0.name.lowercased()) < ($1.browser, $1.everySite ? 0 : 1, $1.name.lowercased()) }
    }

    /// Installed browsers whose folder macOS does not let this program look into.
    public static func unreadable(home: String = NSHomeDirectory()) -> [String] {
        browsers.filter { _, folder in
            let path = home + "/Library/Application Support/" + folder
            return FileManager.default.fileExists(atPath: path)
                && (try? FileManager.default.contentsOfDirectory(atPath: path)) == nil
        }.map { $0.0 }
    }

    /// Lines of /etc/hosts beyond what macOS ships with.
    public static func customHosts(_ text: String) -> [String] {
        text.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.filter { line in
            guard !line.isEmpty, !line.hasPrefix("#") else { return false }
            let parts = line.split(whereSeparator: \.isWhitespace).map(String.init)
            return !(parts.count == 2 && ["127.0.0.1 localhost", "255.255.255.255 broadcasthost", "::1 localhost"].contains(parts.joined(separator: " ")))
        }
    }

    /// Switched-on entries from `scutil --proxy`.
    public static func proxies(_ text: String) -> [String] {
        let names = ["HTTPEnable": "Web (HTTP) proxy", "HTTPSEnable": "Secure web (HTTPS) proxy", "SOCKSEnable": "SOCKS proxy",
                     "ProxyAutoConfigEnable": "Automatic proxy script"]
        return text.split(separator: "\n").compactMap { line in
            let parts = line.split(separator: ":").map { $0.trimmingCharacters(in: .whitespaces) }
            return parts.count == 2 && parts[1] == "1" ? names[parts[0]] : nil
        }
    }

    public static func sections(_ extensions: [Extension], unreadable: [String] = [], hosts: String?, proxy: String?, dns: String?) -> [InsightSection] {
        let rows = extensions.map { e -> Insight in
            var note = e.everySite ? "Can read and change every web page you visit." : "Limited to certain sites, or none."
            if !e.extras.isEmpty { note += " Also: " + e.extras.joined(separator: ", ") + "." }
            return Insight("\(e.name) (\(e.browser))", e.everySite ? "All sites" : "Limited", note: note,
                           status: e.everySite ? .warning : .info)
        }
        // Never say "none" about something that could not be looked at.
        let blocked = unreadable.map {
            Insight($0, "Could not look", note: "Give StorageLens Full Disk Access to list its extensions.", status: .unknown,
                    settings: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles")
        }
        var network: [Insight] = []
        if let proxy {
            let on = proxies(proxy)
            network.append(on.isEmpty ? Insight("Proxy", "None", status: .good)
                : Insight("Proxy", on.joined(separator: ", "), note: "Your web traffic goes through another server. Fine if you or your organisation set it up.",
                          status: .warning, settings: "x-apple.systempreferences:com.apple.Network-Settings.extension"))
        }
        if let hosts {
            let custom = customHosts(hosts)
            network.append(custom.isEmpty ? Insight("Hosts file", "Unchanged", status: .good)
                : Insight("Hosts file", "\(custom.count) added line(s)", note: custom.prefix(5).joined(separator: " · "),
                          status: .info, path: "/etc/hosts"))
        }
        if let dns {
            let servers = Set(dns.split(separator: "\n").filter { $0.contains("nameserver[") }
                .compactMap { $0.split(separator: ":", maxSplits: 1).last?.trimmingCharacters(in: .whitespaces) })
            network.append(Insight("DNS servers", servers.isEmpty ? "Unknown" : servers.sorted().joined(separator: ", "),
                                   note: "Looks up web addresses. Usually your router or one you chose."))
        }
        return [
            InsightSection("Browser extensions (remove ones you do not recognise, inside the browser)",
                           rows.isEmpty && blocked.isEmpty
                               ? [Insight("None found", note: "Safari extensions are listed in Safari > Settings > Extensions.")]
                               : blocked + rows),
            InsightSection("Network settings adware likes to change", network),
        ]
    }

    public static func check(home: String = NSHomeDirectory()) -> [InsightSection] {
        sections(extensions(home: home), unreadable: unreadable(home: home), hosts: try? String(contentsOfFile: "/etc/hosts", encoding: .utf8),
                 proxy: Probe.read("/usr/sbin/scutil", ["--proxy"]), dns: Probe.read("/usr/sbin/scutil", ["--dns"]))
    }
}
