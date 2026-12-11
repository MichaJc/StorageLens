import Foundation

public struct LocalModel: Identifiable {
    public enum Tool: String { case ollama = "Ollama", lmStudio = "LM Studio", huggingFace = "Hugging Face" }
    public let tool: Tool
    public let name: String
    /// Folder to move, or the manifest file for Ollama.
    public let path: String
    public let size: Int64
    /// What removing only this model would free (Ollama models can share files).
    public let frees: Int64
    /// When the model's files were last written, usually the download.
    public let modified: Date?
    public var id: String { path }
}

public enum ModelStore {
    public static func all(home: String = NSHomeDirectory()) -> [LocalModel] {
        (ollama(home + "/.ollama/models") + lmStudio(home) + huggingFace(home + "/.cache/huggingface/hub"))
            .sorted { $0.size > $1.size }
    }

    private static func list(_ path: String) -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: path)) ?? []).filter { !$0.hasPrefix(".") }.sorted()
    }

    /// Size on disk and newest write. Links are not followed, so shared files count once.
    static func measure(_ path: String) -> (size: Int64, modified: Date?) {
        var st = stat()
        guard lstat(path, &st) == 0 else { return (0, nil) }
        if st.st_mode & S_IFMT != S_IFDIR {
            return (Int64(st.st_blocks) * 512, Date(timeIntervalSince1970: TimeInterval(st.st_mtimespec.tv_sec)))
        }
        var size = Int64(st.st_blocks) * 512
        var newest: Date?
        for name in (try? FileManager.default.contentsOfDirectory(atPath: path)) ?? [] {
            let child = measure(path + "/" + name)
            size += child.size
            if let d = child.modified, d > (newest ?? .distantPast) { newest = d }
        }
        return (size, newest)
    }

    private struct Manifest: Decodable {
        struct Layer: Decodable { let digest: String; let size: Int64 }
        let config: Layer?
        let layers: [Layer]
    }

    private static func ollama(_ base: String) -> [LocalModel] {
        var found: [String: (path: String, blobs: [String: Int64], modified: Date?)] = [:]
        // Layout: <manifests>/<registry>/<namespace>/<model>/<tag>
        for root in ["manifests", "manifests-v2"] {
            let top = base + "/" + root
            for registry in list(top) {
                for space in list(top + "/" + registry) {
                    for model in list(top + "/" + registry + "/" + space) {
                        for tag in list("\(top)/\(registry)/\(space)/\(model)") {
                            let path = "\(top)/\(registry)/\(space)/\(model)/\(tag)"
                            guard let data = FileManager.default.contents(atPath: path),
                                  let manifest = try? JSONDecoder().decode(Manifest.self, from: data) else { continue }
                            // The name as `ollama list` shows it.
                            var name = "\(model):\(tag)"
                            if registry != "registry.ollama.ai" { name = "\(registry)/\(space)/\(name)" }
                            else if space != "library" { name = "\(space)/\(name)" }
                            var blobs: [String: Int64] = [:]
                            for layer in manifest.layers + (manifest.config.map { [$0] } ?? []) { blobs[layer.digest] = layer.size }
                            let written = (try? FileManager.default.attributesOfItem(atPath: path))?[.modificationDate] as? Date
                            if found[name] == nil { found[name] = (path, blobs, written) }
                        }
                    }
                }
            }
        }
        var users: [String: Int] = [:]
        found.values.forEach { $0.blobs.keys.forEach { users[$0, default: 0] += 1 } }
        return found.map { name, m in
            LocalModel(tool: .ollama, name: name, path: m.path, size: m.blobs.values.reduce(0, +),
                       frees: m.blobs.filter { users[$0.key] == 1 }.values.reduce(0, +), modified: m.modified)
        }
    }

    private static func lmStudio(_ home: String) -> [LocalModel] {
        [home + "/.lmstudio/models", home + "/.cache/lm-studio/models"].flatMap { base in
            list(base).flatMap { publisher in
                list(base + "/" + publisher).map { model in
                    let path = "\(base)/\(publisher)/\(model)"
                    let m = measure(path)
                    return LocalModel(tool: .lmStudio, name: "\(publisher)/\(model)", path: path,
                                      size: m.size, frees: m.size, modified: m.modified)
                }
            }
        }
    }

    private static func huggingFace(_ base: String) -> [LocalModel] {
        list(base).filter { $0.hasPrefix("models--") || $0.hasPrefix("datasets--") }.map { folder in
            let path = base + "/" + folder
            let m = measure(path)
            var parts = folder.components(separatedBy: "--")
            let kind = parts.removeFirst()
            let name = parts.joined(separator: "/") + (kind == "datasets" ? " (dataset)" : "")
            return LocalModel(tool: .huggingFace, name: name, path: path, size: m.size, frees: m.size, modified: m.modified)
        }
    }

    /// `ollama rm`. Permanent; only call after the user has confirmed. Always recorded.
    public static func removeOllama(_ model: LocalModel, executable: String, cleaner: Cleaner, source: String) throws {
        try cleaner.recorded(.deleted, "Ollama model \(model.name)", size: model.frees, source: source) {
            guard model.tool == .ollama, !model.name.hasPrefix("-") else { throw CleanError("Not an Ollama model.") }
            try Command.run(executable, ["rm", model.name])
        }
    }
}

public enum Command {
    public static func find(_ name: String) -> String? {
        ["/usr/local/bin/", "/opt/homebrew/bin/", "/usr/bin/"].map { $0 + name }
            .first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    /// Runs a program directly (no shell) and throws with its message if it fails.
    static func run(_ executable: String, _ arguments: [String]) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        let errors = Pipe()
        process.standardOutput = FileHandle.nullDevice
        process.standardError = errors
        try process.run()
        let data = errors.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            let text = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            throw CleanError(text.isEmpty ? "The command failed (\(process.terminationStatus))." : text)
        }
    }
}
