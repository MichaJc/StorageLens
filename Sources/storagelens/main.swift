import CoreServices
import Foundation
import StorageCore

// Read-only command line companion, plus `selftest`, which works on a throwaway folder only.
let args = Array(CommandLine.arguments.dropFirst())
let command = args.first ?? ""

func fail(_ message: String) -> Never { FileHandle.standardError.write(Data((message + "\n").utf8)); exit(1) }

switch command {
case "scan", "classify":
    let path = args.count > 1 ? args[1] : NSHomeDirectory()
    let start = Date()
    guard let result = Scanner.scan(path, excluding: Exclusions(Exclusions.cloudDefaults())) else { fail("Cannot scan \(path)") }
    print("\(path): \(result.root.size / 1024) KiB (\(formatBytes(result.root.size))), \(result.fileCount) files, "
          + "\(result.inaccessible.count) unreadable, \(String(format: "%.1f", -start.timeIntervalSinceNow))s")
    if command == "classify" {
        let rules = Rulebook()
        let analysis = Analysis(root: result.root, rules: rules)
        print("\nCategories:")
        for (category, size) in analysis.categories { print("  \(formatBytes(size))\t\(category.rawValue)") }
        print("\nSuggestions:")
        for f in analysis.findings.prefix(40) {
            print("  \(formatBytes(f.node.size))\t\(f.verdict.safety.rawValue)\t\(f.node.path)")
        }
    }
case "selftest":
    guard args.count > 1 else { fail("usage: storagelens selftest <empty scratch dir>") }
    // Refuse anything but an empty folder, so the tests can never mix with real files.
    let scratch = URL(fileURLWithPath: args[1]).standardizedFileURL.resolvingSymlinksInPath().path
    var isFolder: ObjCBool = false
    guard FileManager.default.fileExists(atPath: scratch, isDirectory: &isFolder), isFolder.boolValue,
          (try? FileManager.default.contentsOfDirectory(atPath: scratch))?.isEmpty == true else {
        fail("selftest needs an empty folder, for example: storagelens selftest \"$(mktemp -d)\"")
    }
    await selfTest(in: scratch)
case "oneclick":
    // Read-only listing; the command line tool never moves anything.
    let items = SafeClean.find(rules: Rulebook(), running: SafeClean.processNames(),
                               excluded: Exclusions(Exclusions.cloudDefaults()))
    for i in items { print("\(formatBytes(i.size))\t\(i.path)") }
    print("total \(formatBytes(items.reduce(0) { $0 + $1.size }))")
case "apps":
    let un = Uninstaller()
    for a in un.apps() { print("\(a.name)\t\(un.refusal(a) ?? "can be uninstalled")") }
    print("\nPossible leftovers:")
    for f in un.leftovers(isInstalled: { id in
        LSCopyApplicationURLsForBundleIdentifier(id as CFString, nil) != nil
    }) { print("\(formatBytes(f.size))\t\(f.path)") }
case "security":
    for i in SecurityCheck.startupItems() { print("\(i.signature.label)\t\(i.label)\t\(i.warnings.joined(separator: " "))") }
case "activity":
    for u in await ActivityMonitor.measure(seconds: 10, windowed: []).prefix(12) {
        print("\(u.name)\tcpu \(Int(u.cpu))%\tmem \(formatBytes(u.memory))\twrote \(formatBytes(u.written))\t\(u.flags.joined(separator: " "))")
    }
case "report":
    let sections: [InsightSection]
    switch args.count > 1 ? args[1] : "" {
    case "health": sections = Health.check()
    case "awake": sections = Awake.check()
    case "hogs": sections = Hogs.find()
    case "privacy": sections = Privacy.check { $0 }
    case "crashes": sections = Crashes.check()
    case "backup": sections = BackupBloat.check()
    case "spotlight": sections = SpotlightStatus.check()
    case "browsers": sections = Browsers.check()
    case "attention":
        let found = Checkup.run()
        sections = [InsightSection("Needs attention", found.isEmpty ? [Insight("Nothing stands out", status: .good)]
            : found.map { Insight($0.title, $0.value, status: .warning) })]
    case "slow": sections = SlowCheck.check()
    case "network": sections = NetworkCheck.check()
    case "export": print(MacReport.make()); sections = []
    case "find": sections = [InsightSection("Matches", (FindNow.search(CommandLine.arguments.dropFirst(3).joined(separator: " "),
        excluded: Exclusions(Exclusions.cloudDefaults())) ?? []).prefix(8).map { Insight($0.name, $0.path) })]
    case "updates":
        let info = NSDictionary(contentsOfFile: "StorageLens.app/Contents/Info.plist") as? [String: Any]
        let result = Updates.buildInfo(info).map { Updates.check(source: $0.source, commit: $0.commit) } ?? .failed("No build info.")
        sections = [InsightSection("Updates", [Insight("\(result)")])]
    case "developer": sections = DeveloperTools.check() + GitRepos.find(excluded: Exclusions(Exclusions.cloudDefaults()))
    case "savings":
        let list = Savings.find(held: Cleaner().held(), rules: Rulebook(), running: SafeClean.processNames(),
                                excluded: Exclusions(Exclusions.cloudDefaults()))
        sections = [InsightSection("Savings", list.map { Insight($0.title, "\(formatBytes($0.bytes)) (\($0.count))") })]
    case "space":
        let v = VolumeInfo.current()
        sections = SpaceReport.sections(apfs: Probe.read("/usr/sbin/diskutil", ["apfs", "list", "-plist"]),
                                        scanned: nil, unreadable: 0, purgeable: v.purgeable, snapshots: v.snapshots.count)
    default: fail("usage: storagelens report health|awake|space|hogs|privacy|crashes|developer|savings")
    }
    for section in sections {
        print("\n## \(section.title)")
        for row in section.rows { print("  [\(row.status)] \(row.title): \(row.value)") }
    }
default:
    fail("usage: storagelens scan|classify [path] | selftest <empty scratch dir>")
}
