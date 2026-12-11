import Foundation

/// One line of a read-only report.
public struct Insight: Identifiable {
    public enum Status { case good, warning, info, unknown }
    public let id = UUID()
    public let title: String
    public let value: String
    public let note: String
    public let status: Status
    /// A file or folder the line is about, for "Reveal in Finder".
    public let path: String?
    /// A System Settings page that deals with it.
    public let settings: String?

    public init(_ title: String, _ value: String = "", note: String = "", status: Status = .info,
                path: String? = nil, settings: String? = nil) {
        self.title = title
        self.value = value
        self.note = note
        self.status = status
        self.path = path
        self.settings = settings
    }
}

public struct InsightSection: Identifiable {
    public let id = UUID()
    public let title: String
    public let rows: [Insight]
    public init(_ title: String, _ rows: [Insight]) {
        self.title = title
        self.rows = rows
    }
}

/// Runs a macOS tool that only reports. No shell is involved.
public enum Probe {
    /// Standard output, or nil if the tool is missing, fails or takes too long.
    public static func read(_ executable: String, _ arguments: [String], timeout: TimeInterval = 20,
                            allowFailure: Bool = false, environment: [String: String] = [:]) -> String? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        if !environment.isEmpty {
            process.environment = ProcessInfo.processInfo.environment.merging(environment) { _, new in new }
        }
        let out = Pipe()
        process.standardOutput = out
        process.standardError = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return nil }
        let timer = DispatchWorkItem { if process.isRunning { process.terminate() } }
        DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: timer)
        let data = out.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        timer.cancel()
        guard allowFailure || process.terminationStatus == 0 else { return nil }
        return String(decoding: data, as: UTF8.self)
    }

    static func plist(_ text: String?) -> [String: Any]? {
        guard let data = text?.data(using: .utf8) else { return nil }
        return (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [String: Any]
    }

    /// The first `"key" = 123` or `"key"=123` in ioreg output.
    static func number(_ key: String, in text: String) -> Int? {
        guard let range = text.range(of: "\"\(key)\"\\s*=\\s*[0-9]+", options: .regularExpression) else { return nil }
        return Int(text[range].reversed().prefix { $0.isNumber }.reversed().map(String.init).joined())
    }
}
