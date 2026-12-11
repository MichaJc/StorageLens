import Foundation

/// Compares the version this app was built from with the newest one on GitHub.
/// Uses `git fetch` in the source folder: it downloads new commits but changes none of your files.
public enum Updates {
    public enum Result: Equatable {
        case upToDate
        /// Titles of the new changes, newest first.
        case available([String])
        case failed(String)
    }

    /// Where the app was built from, written into the app by build.sh.
    public static func buildInfo(_ info: [String: Any]?) -> (source: String, commit: String)? {
        guard let source = info?["StorageLensSource"] as? String, let commit = info?["StorageLensCommit"] as? String,
              !source.isEmpty, commit.count >= 7 else { return nil }
        return (source, commit)
    }

    static func git(_ folder: String, _ arguments: [String], timeout: TimeInterval = 30) -> String? {
        Probe.read("/usr/bin/git", ["-C", folder] + arguments, timeout: timeout,
                   environment: ["GIT_TERMINAL_PROMPT": "0", "PATH": "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin"])
    }

    public static func check(source: String, commit: String, fetch: Bool = true) -> Result {
        guard FileManager.default.fileExists(atPath: source + "/.git") else {
            return .failed("The source folder \(source) is gone, so there is nothing to compare with.")
        }
        guard commit.allSatisfy(\.isHexDigit) else { return .failed("The app does not know which version it is.") }
        if fetch, git(source, ["fetch", "--quiet", "origin"], timeout: 60) == nil {
            return .failed("Could not reach GitHub. Check your internet connection or your GitHub login.")
        }
        guard let branch = git(source, ["rev-parse", "--abbrev-ref", "origin/HEAD"])?.trimmingCharacters(in: .whitespacesAndNewlines)
                ?? Optional("origin/main"),
              let log = git(source, ["log", "--format=%s", "\(commit)..\(branch)"]) else {
            return .failed("Could not compare versions.")
        }
        let titles = log.split(separator: "\n").map(String.init)
        return titles.isEmpty ? .upToDate : .available(titles)
    }

    /// What to run in Terminal to update. Shown for copying; StorageLens does not run it.
    public static func command(source: String) -> String {
        "cd '\(source.replacingOccurrences(of: "'", with: "'\\''"))' && git pull --ff-only && ./build.sh"
    }
}
