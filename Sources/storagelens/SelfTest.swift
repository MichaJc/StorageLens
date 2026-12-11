import Foundation
import StorageCore

func selfTest(in directory: String) async {
    let fm = FileManager.default
    guard let real = realpath(directory, nil) else { fail("No such directory") }
    let home = String(cString: real) + "/home"
    free(real)
    guard !fm.fileExists(atPath: home) else { fail("\(home) already exists") }

    func file(_ relative: String, bytes: Int = 1000) {
        let path = home + "/" + relative
        try! fm.createDirectory(atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        fm.createFile(atPath: path, contents: Data(count: bytes))
    }
    var failures = 0
    func expect(_ ok: Bool, _ what: String) {
        print((ok ? "ok    " : "FAIL  ") + what)
        if !ok { failures += 1 }
    }

    let rules = Rulebook(home: home)
    let cleaner = Cleaner(rules: rules)
    func refused(_ relative: String, _ what: String, running: Set<String> = []) {
        let path = relative.hasPrefix("/") ? relative : home + "/" + relative
        do { try cleaner.check(path, running: running); expect(false, what) } catch { expect(true, what) }
    }

    file("Library/Caches/com.example.app/a/data", bytes: 5000)
    file("Library/Caches/com.example.app/b")
    file("Library/Keychains/login.keychain-db")
    file("project/nested/Keychains/secret")
    file("stuff/My.photoslibrary/p")
    file(".ssh/id")
    file("Documents/note")
    try! fm.createSymbolicLink(atPath: home + "/link", withDestinationPath: home + "/Library")

    refused(home, "home itself")
    refused("Library", "~/Library")
    refused("library/keychains", "Keychains, other letter case")
    refused("Library/Keychains/login.keychain-db", "a keychain file")
    refused("project", "folder with nested Keychains")
    refused("stuff", "folder containing a Photos library")
    refused(".ssh", "SSH keys")
    refused("Documents", "the Documents folder itself")
    refused("link/Caches", "path through a symlink")
    refused("Documents/../.ssh", "path with ..")
    refused("/System/Library", "outside home")
    refused("Library/Caches/com.example.app", "cache of a running app", running: ["com.example.app"])
    expect(rules.verdict(for: home + "/Library/Caches/com.example.app").safety == .safe, "app cache is safe")
    expect(rules.verdict(for: home + "/whatever").safety == .unknown, "unmatched is unknown")
    expect(rules.verdict(for: "/System/Volumes/Data" + home + "/.ssh/id").safety == .never, "data volume path is normalised")

    file("Library/Caches/other/keep/big", bytes: 3_000_000)
    file("Library/Caches/other/rest", bytes: 2_000_000)
    let excluded = Exclusions([home + "/Library/Caches/other/keep"])
    var guarded = Cleaner(rules: rules)
    guarded.excluded = excluded
    for path in ["Library/Caches/other", "Library/Caches/other/keep", "Library/Caches/other/keep/big"] {
        do { try guarded.check(home + "/" + path); expect(false, "excluded: " + path) } catch { expect(true, "excluded is not cleaned: " + path) }
    }
    let all = Scanner.scan(home + "/Library/Caches/other")!.root.size
    let some = Scanner.scan(home + "/Library/Caches/other", excluding: excluded)!.root.size
    expect(all >= 5_000_000 && some >= 2_000_000 && some < 3_000_000, "scan leaves excluded folders out")

    var state = VolumeInfo()
    state.total = 1_000_000_000_000
    state.free = 500_000_000_000
    state.uptime = 86_400
    state.swapFiles = 1_500_000_000
    expect(state.restartAdvice == nil, "no restart advice for little swap")
    state.uptime = 10 * 86_400
    expect(state.restartAdvice != nil, "restart advised after a long uptime with swap")
    state.uptime = 3600
    state.swapFiles = 8_000_000_000
    expect(state.restartAdvice != nil, "restart advised for large swap")

    for (path, safety) in [("Library/Caches/com.apple.Safari", Safety.caution), ("Library/Caches/CloudKit", .caution),
                           (".cache/huggingface", .caution), (".cache/pip", .safe), (".cache/other", .caution)] {
        expect(rules.verdict(for: home + "/" + path).safety == safety, "specific rule wins: " + path)
    }
    expect(rules.verdict(for: home + "/.cache/huggingface").category == .models, "huggingface counts as AI models")

    // Advisor: what gets sent, and how the answer is read (with a stand-in for claude).
    file("tool/jdoe-notes.txt me@example.com/x", bytes: 2_000_000)
    file("tool/Keychains/secretname", bytes: 2_000_000)
    let tree = Scanner.scan(home + "/tool")!.root
    let builder = AdvicePrompt(rules: rules, user: "jdoe")
    let sent = builder.itemsPrompt([builder.facts(id: 0, node: tree, appInstalled: nil)!])
    expect(sent.contains("~/tool") && !sent.contains(home), "home path is hidden")
    expect(!sent.contains("jdoe") && !sent.contains("me@example.com"), "account name and e-mail are hidden")
    expect(!sent.lowercased().contains("keychains"), "protected contents are not sent")
    let ssh = Node(name: home + "/.ssh", isDirectory: true, parent: nil)
    expect(builder.facts(id: 1, node: ssh, appInstalled: nil) == nil, "protected items are never sent")

    let fake = home + "/fake/claude"
    try? FileManager.default.createDirectory(atPath: home + "/fake", withIntermediateDirectories: true)
    func script(_ body: String) {
        try! ("#!/bin/sh\n" + body + "\n").write(toFile: fake, atomically: true, encoding: .utf8)
        chmod(fake, 0o755)
    }
    script("""
    printf '%s\\n' "$@" > \(home)/args
    cat > \(home)/stdin
    echo '{"is_error":false,"structured_output":{"items":[{"id":0,"safety":"caution","what":"w","ifDeleted":"d","howTo":"h","confidence":"low"}]}}'
    """)
    do {
        let answers = try await ClaudeClient(executable: fake).advise(sent)
        expect(answers.first?.safety == .caution, "answer is read")
        let args = (try? String(contentsOfFile: home + "/args", encoding: .utf8)) ?? ""
        expect(args.contains("--tools\n\n") && args.contains("--safe-mode"), "claude gets no tools")
        expect((try? String(contentsOfFile: home + "/stdin", encoding: .utf8)) == sent, "exactly the previewed text is sent")
        var store = AdviceStore(url: URL(fileURLWithPath: home + "/advice.json"))
        store.save(answers[0], for: home + "/tool", megabytes: 4)
        expect(AdviceStore(url: store.url)[home + "/tool"]?.advice.what == "w", "answer is remembered")
    } catch { expect(false, "advisor: \(error.localizedDescription)") }
    script("cat > \(home)/stdin; echo '{\"is_error\":false,\"structured_output\":{\"reply\":\"ready\"}}'")
    do {
        expect(try await ClaudeClient(executable: fake).check() == "ready"
               && (try? String(contentsOfFile: home + "/stdin", encoding: .utf8))?.contains("ready") == true, "connection test works")
    } catch { expect(false, "connection test: \(error.localizedDescription)") }
    script("echo '{\"is_error\":true,\"result\":\"Not logged in\"}'; exit 1")
    do { _ = try await ClaudeClient(executable: fake).advise("x"); expect(false, "errors are reported") }
    catch { expect(error.localizedDescription.contains("Not logged in"), "errors are reported") }

    // `live` makes one real request about made-up data.
    if CommandLine.arguments.contains("live"), let real = ClaudeClient.findExecutable() {
        do {
            let answers = try await ClaudeClient(executable: real).advise(sent)
            expect(answers.contains { $0.id == 0 }, "real Claude answered: \(answers.first.map { "\($0.safety) - \($0.what)" } ?? "")")
            var volume = VolumeInfo(); volume.total = 1_000_000_000_000; volume.free = 50_000_000_000
            let report = try await ClaudeClient(executable: real).report(builder.reportPrompt(volume: volume, analysis: Analysis()))
            expect(!report.summary.isEmpty, "real Claude report: \(report.steps.count) steps")
        } catch { expect(false, "live: \(error.localizedDescription)") }
    }

    file("tools/Thing.app/Contents/Libraries/lib")
    refused("tools/Thing.app/Contents/Libraries", "inside an app bundle")
    expect(rules.verdict(for: home + "/Library/Application Support/StorageLens/Holding/x").category == .holding, "Holding has its own category")

    // One-click clean: a narrow list, and never a running app's cache.
    for name in ["com.vendor.tool", "com.vendor.busy", "com.spotify.client", "com.apple.thing", "plainname"] {
        file("Library/Caches/\(name)/x", bytes: 2_000_000)
    }
    file("project/.pio/x", bytes: 2_000_000)
    let quick = SafeClean.find(rules: rules, running: ["com.vendor.busy"]).map { String($0.path.dropFirst(home.count + 1)) }
    expect(quick.contains("Library/Caches/com.vendor.tool"), "one-click finds an app cache")
    expect(quick.allSatisfy { !$0.contains("busy") && !$0.contains("spotify") && !$0.contains("apple") && !$0.contains("plainname") && !$0.contains("pio") },
           "one-click leaves running, offline, Apple, unknown and project items")

    // Uninstaller, with a pretend Applications folder.
    func app(_ relative: String, _ id: String) {
        file(relative + "/Contents/Info.plist")
        try! (["CFBundleIdentifier": id] as NSDictionary).write(to: URL(fileURLWithPath: home + "/" + relative + "/Contents/Info.plist"))
    }
    app("Apps/Demo Tool.app", "com.demo.tool")
    app("Apps/Net.app", "com.net.filter")
    app("Apps/Apple.app", "com.apple.thing")
    app("Elsewhere/Other.app", "com.other.app")
    file("SysLib/PrivilegedHelperTools/com.net.helper")
    file("Library/Preferences/com.demo.tool.plist")
    file("Library/Application Support/Demo Tool/d")
    file("Library/Application Support/com.gone.app/d", bytes: 2_000_000)
    file("Library/Application Support/com.demo.tool.helper/d", bytes: 2_000_000)
    let un = Uninstaller(rules: rules, appRoots: [home + "/Apps"], systemLibrary: home + "/SysLib")
    func appRefused(_ relative: String, _ what: String, running: Set<String> = []) {
        do { try cleaner.checkApp(home + "/" + relative, uninstaller: un, running: running); expect(false, what) }
        catch { expect(true, what) }
    }
    appRefused("Apps/Net.app", "app with admin helper is refused")
    appRefused("Apps/Apple.app", "Apple app is refused")
    appRefused("Elsewhere/Other.app", "app outside Applications is refused")
    appRefused("Apps/Demo Tool.app", "running app is refused", running: ["com.demo.tool"])
    appRefused("Apps/Demo Tool.app/Contents", "part of an app is refused")
    let demo = un.apps().first { $0.bundleID == "com.demo.tool" }!
    let related = un.related(demo)
    expect(related.contains { $0.certain && $0.path.hasSuffix("com.demo.tool.plist") }, "preferences are matched exactly")
    expect(related.contains { !$0.certain && $0.path.hasSuffix("Demo Tool") }, "name-only match is not pre-ticked")
    let orphans = un.leftovers { _ in false }.map { $0.path }
    expect(orphans.contains { $0.hasSuffix("com.gone.app") } && !orphans.contains { $0.contains("com.demo") }, "leftovers skip installed apps' helpers")
    do {
        let held = try cleaner.holdApp(demo.path, size: 1, uninstaller: un, running: [], source: "test")
        try cleaner.restore(held, source: "test")
        expect(fm.fileExists(atPath: demo.path), "app can be moved and restored")
    } catch { expect(false, "uninstall: \(error.localizedDescription)") }

    // Duplicates: same size is not enough, one copy always stays.
    func write(_ relative: String, _ byte: UInt8) {
        file(relative)
        fm.createFile(atPath: home + "/" + relative, contents: Data(repeating: byte, count: 1_500_000))
    }
    write("dup/a", 1); write("dup/b", 1); write("dup/c", 2)
    link(home + "/dup/a", home + "/dup/hardlink")
    write("dup/.hidden", 1); write("dup/X.app/inner", 1)
    let groups = FileSearch.duplicates([home + "/dup"])
    expect(groups.count == 1 && groups[0].files.count == 2, "finds real duplicates only")
    if let g = groups.first {
        let all = Set(g.files.map { $0.path })
        expect(!g.mayRemove(all) && g.removable(all).isEmpty, "never removes every copy")
        expect(g.removable([g.files[1].path]).count == 1, "one copy can be removed")
        try! fm.removeItem(atPath: g.files[0].path)
        expect(g.removable([g.files[1].path]).isEmpty, "keeps the last copy if the other vanished")
    }
    try! fm.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -400 * 86_400)], ofItemAtPath: home + "/dup/c")
    let old = FileSearch.old([home + "/dup"], months: 6, minimum: 1_000_000)
    expect(old.map { $0.path } == [home + "/dup/c"], "old files filter")

    expect(Signature.of("/bin/ls").0 == .apple && Signature.of("/nonexistent").0 == .missing, "signature check")
    expect(!SecurityCheck.warnings(program: "/tmp/.x/a", arguments: [], signature: .unsigned).isEmpty, "odd startup item is flagged")
    var heavy = Usage(name: "x", path: "/x"); heavy.cpu = 80; heavy.written = 100_000_000
    expect(ActivityMonitor.flags(heavy, seconds: 10).count == 2, "background load and writes are flagged")

    // Memory suggestions: only ordinary apps can be quit.
    func kind(_ path: String, _ bytes: Int64, regular: Set<String> = []) -> MemoryApp {
        let name = ((path as NSString).lastPathComponent as NSString).deletingPathExtension
        return MemoryAdvisor.describe(name: name, path: path, memory: bytes, processes: 1, regular: regular, accessory: [], frontmost: nil)
    }
    let big: Int64 = 2_000_000_000
    expect(kind("/Applications/Chat.app", big, regular: ["/Applications/Chat.app"]).kind == .suggested, "large idle app is suggested")
    expect(kind("/Applications/Claude.app", big, regular: ["/Applications/Claude.app"]).kind == .careful, "agent host needs care")
    expect(!kind("/usr/libexec/mediaanalysisd", big).canQuit && !kind("/opt/homebrew/bin/node", big).canQuit, "system and background processes cannot be quit")
    expect(!kind("/System/Library/CoreServices/Finder.app", big, regular: ["/System/Library/CoreServices/Finder.app"]).canQuit, "Finder cannot be quit")

    let target = home + "/Library/Caches/com.example.app"
    func listing() -> [String] { (try? fm.subpathsOfDirectory(atPath: target).sorted()) ?? [] }
    let before = listing()
    do {
        let item = try cleaner.hold(target, size: 6000, source: "test")
        expect(!fm.fileExists(atPath: target), "held item left its place")
        expect(cleaner.held().count == 1, "held item is listed")
        try cleaner.restore(item, source: "test")
        expect(listing() == before && cleaner.held().isEmpty, "restore brings back the same tree")
        let again = try cleaner.hold(target, size: 6000, source: "test")
        file("Library/Caches/com.example.app/new")
        do { try cleaner.restore(again, source: "test"); expect(false, "restore never overwrites") } catch { expect(true, "restore never overwrites") }
        try cleaner.purge(again, source: "test")
        expect(cleaner.held().isEmpty, "purge removes the held copy")
    } catch {
        expect(false, "clean and restore: \(error.localizedDescription)")
    }
    // History: successes, refusals and the source are all recorded.
    _ = try? cleaner.hold(home + "/.ssh", size: 1, source: "refused-test")
    let log = cleaner.history.entries()
    expect(cleaner.history.url.path.hasPrefix(home), "test history stays in the test folder")
    expect(log.first?.source == "refused-test" && log.first?.failure != nil, "a refused move is recorded, newest first")
    for action in [HistoryEntry.Action.moved, .restored, .deleted] {
        expect(log.contains { $0.action == action && $0.failure == nil && $0.source == "test" }, "recorded: " + action.rawValue)
    }
    let handle = try! FileHandle(forWritingTo: cleaner.history.url)
    try! handle.seekToEnd(); try! handle.write(contentsOf: Data("damaged\n".utf8)); try! handle.close()
    expect(cleaner.history.entries().count == log.count, "a damaged line is skipped")

    featureTests(home: home, cleaner: cleaner, expect: { expect($0, $1) })

    insightTests(home: home, expect: { expect($0, $1) })
    finderTests(home: home, expect: { expect($0, $1) })
    pictureTests(home: home, expect: { expect($0, $1) })
    savingsTests(home: home, expect: { expect($0, $1) })
    browserTests(home: home, expect: { expect($0, $1) })
    backupAndSearchTests(expect: { expect($0, $1) })
    checkupTests(home: home, expect: { expect($0, $1) })
    print(failures == 0 ? "All checks passed." : "\(failures) check(s) failed.")
    exit(failures == 0 ? 0 : 1)
}
