import Foundation
import SQLite3

/// Which apps hold sensitive permissions. Reads the permission databases and never writes them.
public enum Privacy {
    public struct Grant: Equatable {
        public let service: String
        public let client: String
        public init(service: String, client: String) {
            self.service = service
            self.client = client
        }
    }

    static let services: [(key: String, title: String, why: String, pane: String)] = [
        ("kTCCServiceSystemPolicyAllFiles", "Full Disk Access", "Can read all your files, mail and messages.", "Privacy_AllFiles"),
        ("kTCCServiceScreenCapture", "Screen recording", "Can see everything on your screen.", "Privacy_ScreenCapture"),
        ("kTCCServiceAccessibility", "Control your Mac (Accessibility)", "Can click and type as you.", "Privacy_Accessibility"),
        ("kTCCServiceListenEvent", "Read your keyboard (Input Monitoring)", "Can see what you type.", "Privacy_ListenEvent"),
        ("kTCCServicePostEvent", "Send keystrokes", "Can type and click for you.", "Privacy_Accessibility"),
        ("kTCCServiceCamera", "Camera", "Can use the camera.", "Privacy_Camera"),
        ("kTCCServiceMicrophone", "Microphone", "Can listen.", "Privacy_Microphone"),
        ("kTCCServiceAppleEvents", "Control other apps (Automation)", "Can drive other apps.", "Privacy_Automation"),
        ("kTCCServiceSystemPolicyDocumentsFolder", "Documents folder", "Can read your documents.", "Privacy_FilesAndFolders"),
        ("kTCCServiceSystemPolicyDownloadsFolder", "Downloads folder", "Can read your downloads.", "Privacy_FilesAndFolders"),
        ("kTCCServiceSystemPolicyDesktopFolder", "Desktop folder", "Can read your desktop.", "Privacy_FilesAndFolders"),
    ]

    /// Allowed entries of one database, or nil if it cannot be read or looks different than expected.
    public static func grants(database: String) -> [Grant]? {
        var db: OpaquePointer?
        defer { sqlite3_close(db) }
        // "immutable" reads the file without taking any lock, so macOS can keep writing to it.
        let uri = URL(fileURLWithPath: database).absoluteString + "?immutable=1"
        guard FileManager.default.fileExists(atPath: database),
              sqlite3_open_v2(uri, &db, SQLITE_OPEN_READONLY | SQLITE_OPEN_URI, nil) == SQLITE_OK else { return nil }
        var statement: OpaquePointer?
        defer { sqlite3_finalize(statement) }
        // auth_value 2 = allowed, 3 = limited.
        let query = "SELECT service, client FROM access WHERE auth_value IN (2, 3)"
        guard sqlite3_prepare_v2(db, query, -1, &statement, nil) == SQLITE_OK else { return nil }
        var result: [Grant] = []
        var step = sqlite3_step(statement)
        while step == SQLITE_ROW {
            if let s = sqlite3_column_text(statement, 0), let c = sqlite3_column_text(statement, 1) {
                result.append(Grant(service: String(cString: s), client: String(cString: c)))
            }
            step = sqlite3_step(statement)
        }
        return step == SQLITE_DONE ? result : nil
    }

    /// `name` turns a bundle ID or path into a readable name, or nil if no such app is installed.
    public static func sections(grants: [Grant], unreadable: Int, name: (String) -> String?) -> [InsightSection] {
        var sections: [InsightSection] = []
        if unreadable > 0 {
            sections.append(InsightSection("Incomplete", [Insight("\(unreadable) permission list(s) could not be read",
                note: "StorageLens needs Full Disk Access for this.", status: .unknown,
                settings: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles")]))
        }
        for service in services {
            let clients = Set(grants.filter { $0.service == service.key }.map { $0.client }).sorted()
            guard !clients.isEmpty else { continue }
            let settings = "x-apple.systempreferences:com.apple.preference.security?\(service.pane)"
            sections.append(InsightSection("\(service.title): \(service.why)", clients.map { client in
                let apple = client.hasPrefix("com.apple.") || client.hasPrefix("/System/") || client.hasPrefix("/usr/")
                if let shown = name(client) {
                    return Insight(shown, "Allowed", note: client, status: apple ? .good : .info, settings: settings)
                }
                return Insight(client, "App not found", note: apple ? "Part of macOS." : "The app seems to be gone but the permission remains.",
                               status: apple ? .info : .warning, settings: settings)
            }))
        }
        if sections.isEmpty { sections.append(InsightSection("Permissions", [Insight("No granted permissions found")])) }
        return sections
    }

    public static func check(home: String = NSHomeDirectory(), name: (String) -> String?) -> [InsightSection] {
        let databases = ["/Library/Application Support/com.apple.TCC/TCC.db", home + "/Library/Application Support/com.apple.TCC/TCC.db"]
        let read = databases.map { grants(database: $0) }
        return sections(grants: read.compactMap { $0 }.flatMap { $0 }, unreadable: read.filter { $0 == nil }.count, name: name) + [SystemExtensions.check()]
    }
}
