import Foundation

public struct HistoryEntry: Codable, Identifiable {
    public enum Action: String, Codable {
        case moved = "Moved to Holding"
        case restored = "Restored"
        case deleted = "Deleted permanently"
        case quit = "Asked to quit"
        case offloaded = "Removed local download"
    }
    public var id = UUID()
    public var date = Date()
    public let action: Action
    public let path: String
    public let size: Int64
    /// The button or screen that started it.
    public let source: String
    /// Why it did not happen, or nil if it did.
    public let failure: String?
    /// Which copy of the program did it.
    public var program = Bundle.main.executablePath ?? ""
}

/// One JSON object per line, only ever appended to.
public struct History {
    public let url: URL

    public init(url: URL) { self.url = url }

    public func add(_ action: HistoryEntry.Action, _ path: String, size: Int64 = 0, source: String, failure: String? = nil) {
        let entry = HistoryEntry(action: action, path: path, size: size, source: source, failure: failure)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        guard var line = try? encoder.encode(entry) else { return }
        line.append(0x0A)
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let file = open(url.path, O_WRONLY | O_APPEND | O_CREAT, 0o600)
        guard file >= 0 else { return }
        defer { close(file) }
        line.withUnsafeBytes { _ = write(file, $0.baseAddress, $0.count) }
    }

    /// Newest first. A damaged line is skipped, not fatal.
    public func entries() -> [HistoryEntry] {
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { return [] }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return text.split(separator: "\n").reversed().compactMap { try? decoder.decode(HistoryEntry.self, from: Data($0.utf8)) }
    }
}
