import Foundation
import SQLite3
import ImageIO
import StorageCore

/// Parsers are checked against saved tool output, so results do not depend on this Mac.
func insightTests(home: String, expect: (Bool, String) -> Void) {
    let apfs = """
    <?xml version="1.0" encoding="UTF-8"?><plist version="1.0"><dict><key>Containers</key><array>
    <dict><key>CapacityCeiling</key><integer>500</integer><key>CapacityFree</key><integer>500</integer>
      <key>Volumes</key><array><dict><key>Name</key><string>xART</string><key>Roles</key><array><string>xART</string></array></dict></array></dict>
    <dict><key>CapacityCeiling</key><integer>1000</integer><key>CapacityFree</key><integer>200</integer><key>Volumes</key><array>
      <dict><key>Name</key><string>Data</string><key>CapacityInUse</key><integer>700</integer><key>Roles</key><array><string>Data</string></array></dict>
      <dict><key>Name</key><string>HD</string><key>CapacityInUse</key><integer>50</integer><key>Roles</key><array><string>System</string></array></dict>
    </array></dict></array></dict></plist>
    """
    let volumes = SpaceReport.volumes(plist: apfs)
    expect(volumes?.capacity == 1000 && volumes?.volumes.map { $0.used } == [700, 50], "disk layout: the container with your data is used")
    expect(SpaceReport.volumes(plist: "nonsense") == nil, "disk layout: bad input gives nothing")

    let battery = Health.battery(#"  "BatteryData" = {"AppleRawMaxCapacity"=7519,"DesignCapacity"=8579}  "CycleCount" = 211"#)
    expect(battery.map { $0.value } == ["87%", "211"], "battery figures are read")
    expect(Health.battery("junk").first?.status == .unknown, "battery: bad input is unknown")
    let protection = Health.protection(filevault: "FileVault is On.", sip: "System Integrity Protection status: disabled.",
                                       gatekeeper: nil, firewall: "Firewall is enabled. (State = 1)", updates: "Automatic checking for updates is turned off")
    expect(protection.map { $0.value } == ["On", "Off", "Unknown", "On", "Off"], "protection switches are read")
    let tm = "====\nName          : My SSD\nKind          : Local\n"
    let date = Date(timeIntervalSince1970: 0)
    let preferences: [String: Any] = ["Destinations": [["SnapshotDates": [date]]]]
    expect(Health.backup(destinations: tm, preferences: preferences, now: date.addingTimeInterval(9 * 86_400)).status == .warning, "an old backup warns")
    expect(Health.backup(destinations: tm, preferences: nil).status == .unknown, "unreadable backup date is unknown")
    expect(Health.backup(destinations: "tmutil: No destinations configured.", preferences: nil).value == "Not set up", "no backup disk")

    let pmset = """
       PreventUserIdleSystemSleep     1
       pid 413(WindowServer): [0x000000200009802a] 00:00:57 UserIsActive named: "tickle"
       pid 1471(Claude Helper (Renderer)): [0x0000097c000187bc] 00:00:57 NoIdleSleepAssertion named: "Electron"
    """
    expect(Awake.holders(pmset) == [.init(process: "Claude Helper (Renderer)", kind: "NoIdleSleepAssertion", reason: "Electron")],
           "sleep holders are read, typing is ignored")
    let sockets = Awake.sockets("p1\ncControlCenter\nf9\nn*:7000\nf10\nn*:7000\np2\ncollama\nn127.0.0.1:11434\n")
    let ports = Awake.sections(assertions: nil, listening: "cControlCenter\nn*:7000\ncmystery\nn*:9999\n", connected: nil)[1].rows
    expect(ports.map { $0.status } == [.info, .warning], "ports: known macOS services are explained, others flagged")
    expect(sockets.count == 2 && Awake.isOpenToNetwork(sockets[0].address) && !Awake.isOpenToNetwork(sockets[1].address),
           "ports: duplicates merged, local ones told apart")

    // Hidden space, with a made-up home folder.
    let fm = FileManager.default
    let h = home + "/hogs"
    try! fm.createDirectory(atPath: h + "/Library/Application Support/MobileSync/Backup/abc", withIntermediateDirectories: true)
    ( ["Device Name": "Test Phone"] as NSDictionary).write(toFile: h + "/Library/Application Support/MobileSync/Backup/abc/Info.plist", atomically: true)
    fm.createFile(atPath: h + "/Library/Application Support/MobileSync/Backup/abc/data", contents: Data(count: 2_000_000))
    let hogs = Hogs.find(home: h, minimum: 1_000_000)
    expect(hogs[0].rows.contains { $0.title.hasSuffix("Test Phone") }, "hidden space: a backup is named after its device")

    // Permission database made for the test.
    let db = home + "/Application Support/tcc.db"
    try! fm.createDirectory(atPath: home + "/Application Support", withIntermediateDirectories: true)
    var handle: OpaquePointer?
    sqlite3_open(db, &handle)
    sqlite3_exec(handle, "CREATE TABLE access(service TEXT, client TEXT, auth_value INTEGER);"
        + "INSERT INTO access VALUES('kTCCServiceCamera','com.example.on',2);"
        + "INSERT INTO access VALUES('kTCCServiceCamera','com.example.off',0);", nil, nil, nil)
    sqlite3_close(handle)
    let before = fm.contents(atPath: db)
    expect(Privacy.grants(database: db) == [.init(service: "kTCCServiceCamera", client: "com.example.on")], "permissions: only allowed ones")
    expect(fm.contents(atPath: db) == before && !fm.fileExists(atPath: db + "-wal") && !fm.fileExists(atPath: db + "-journal"),
           "permissions: the database is not changed")
    expect(Privacy.grants(database: home + "/missing.db") == nil && !fm.fileExists(atPath: home + "/missing.db"),
           "permissions: a missing database is not created")
    fm.createFile(atPath: home + "/bad.db", contents: Data("not a database".utf8))
    expect(Privacy.grants(database: home + "/bad.db") == nil, "permissions: a damaged database reads as unknown")

    let now = Date()
    func parse(_ name: String, _ head: String) -> Crashes.Report? { Crashes.parse(fileName: name, head: head, date: now, path: name) }
    expect(parse("a.ips", #"{"app_name":"Demo","bug_type":"309"}"#)?.kind == .crash, "reports: a crash")
    expect(parse("b.ips", #"{"app_name":"Demo","bug_type":"309","is_simulated":1}"#) == nil, "reports: survived faults are ignored")
    expect(parse("JetsamEvent.ips", #"{"bug_type":"298"}"#)?.kind == .memory, "reports: memory pressure")
    expect(parse("c.diag", "Date/Time: x\nEvent:            disk writes\nCommand:          Demo\n")?.kind == .writes, "reports: heavy writing")
    expect(parse("d.ips", "garbage") == nil, "reports: bad input is skipped")
}

func finderTests(home: String, expect: (Bool, String) -> Void) {
    let fm = FileManager.default
    let root = Node(name: "/r", isDirectory: true, parent: nil)
    func add(_ parent: Node, _ name: String, _ size: Int64, folder: Bool = false) -> Node {
        let n = Node(name: name, isDirectory: folder, parent: parent)
        n.size = size
        parent.children.append(n)
        return n
    }
    root.size = 100
    let films = add(root, "Films", 90, folder: true)
    _ = add(films, "Holiday Film.MOV", 80)
    _ = add(films, "notes.pdf", 5)
    expect(NodeSearch.find(root, text: "film holiday").map { $0.name } == ["Holiday Film.MOV"], "search: all words, any order and case")
    expect(NodeSearch.find(root, text: "", kind: .video).count == 1 && NodeSearch.find(root, text: "", minimum: 85).map { $0.name } == ["Films"],
           "search: by kind and size")
    expect(AppInsights.intelOnly(architectures: [NSBundleExecutableArchitectureX86_64])
           && !AppInsights.intelOnly(architectures: [NSBundleExecutableArchitectureX86_64, NSBundleExecutableArchitectureARM64])
           && !AppInsights.intelOnly(architectures: []), "apps: only pure Intel apps are flagged")
    expect(ScreenCaptures.isCapture("Screenshot 2026-01-01 at 10.00.00.png") && ScreenCaptures.isCapture("Screen Recording 1.mov")
           && !ScreenCaptures.isCapture("Screenshot ideas.txt") && !ScreenCaptures.isCapture("photo.png"), "screenshots are recognised by name")

    let folder = home + "/agents"
    try! fm.createDirectory(atPath: folder, withIntermediateDirectories: true)
    func agent(_ name: String, _ program: String) {
        (["Label": name, "ProgramArguments": [program]] as NSDictionary).write(toFile: folder + "/\(name).plist", atomically: true)
    }
    agent("a", "/bin/ls")
    let memory = StartupMemory(url: URL(fileURLWithPath: home + "/seen.json"))
    let first = SecurityCheck.startupItems(folders: [folder])
    expect(memory.differences(first).isEmpty, "startup: nothing is called new the first time")
    memory.remember(first)
    agent("a", "/bin/cat")
    agent("b", "/bin/ls")
    let changes = memory.differences(SecurityCheck.startupItems(folders: [folder]))
    expect(changes[folder + "/a.plist"] == .changed && changes[folder + "/b.plist"] == .new, "startup: new and changed items are marked")
}

func pictureTests(home: String, expect: (Bool, String) -> Void) {
    func picture(_ name: String, _ draw: (CGContext) -> Void, size: Int = 600, quality: Double = 0.9) {
        let context = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        context.scaleBy(x: CGFloat(size) / 600, y: CGFloat(size) / 600)
        draw(context)
        let url = URL(fileURLWithPath: home + "/pics/" + name)
        try! FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let out = CGImageDestinationCreateWithURL(url as CFURL, "public.jpeg" as CFString, 1, nil)!
        CGImageDestinationAddImage(out, context.makeImage()!, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
        _ = CGImageDestinationFinalize(out)
    }
    func circles(_ c: CGContext) {
        c.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1)); c.fill(CGRect(x: 0, y: 0, width: 600, height: 600))
        c.setFillColor(CGColor(red: 0.8, green: 0.1, blue: 0.1, alpha: 1))
        for i in 0..<4 { c.fillEllipse(in: CGRect(x: 60 + i * 110, y: 60 + i * 110, width: 160, height: 160)) }
    }
    func stripes(_ c: CGContext) {
        c.setFillColor(CGColor(red: 0, green: 0.1, blue: 0.3, alpha: 1)); c.fill(CGRect(x: 0, y: 0, width: 600, height: 600))
        c.setFillColor(CGColor(red: 0.9, green: 0.9, blue: 0, alpha: 1))
        for i in 0..<15 { c.fill(CGRect(x: i * 40, y: 0, width: 14, height: 600)) }
    }
    picture("a.jpg", circles)
    picture("a-small.jpg", circles, size: 400, quality: 0.6)
    picture("b.jpg", stripes)
    let groups = SimilarImages.find([home + "/pics"], threshold: 0.4, minimum: 1)
    expect(groups.count == 1 && Set(groups[0].files.map { ($0.path as NSString).lastPathComponent }) == ["a.jpg", "a-small.jpg"],
           "similar pictures: a resized copy is grouped, a different one is not")
    expect(groups.first?.removable(Set(groups.first!.files.map { $0.path })).isEmpty == true, "similar pictures: never all of a group")

    let prompt = AdvicePrompt(rules: Rulebook(home: "/Users/jane"), user: "jane")
    let sections = [InsightSection("S", [Insight("Time Machine to Janes Disk", "Unknown"),
                                         Insight("/Users/jane/x on Janes-MacBook-Pro", "ID 12345678-ABCD-1234-ABCD-1234567890AB, Serial Number: C02XYZ")])]
    let text = prompt.diagnosisPrompt(question: "Why is Jane's MacBook Pro slow?", sections: sections, computerNames: ["Janes MacBook Pro"])
    expect(!text.contains("jane/") && !text.contains("Janes-MacBook") && !text.contains("Janes Disk")
           && !text.contains("1234567890AB") && !text.contains("C02XYZ"), "diagnosis: name, Mac name, disk, IDs and serial are removed")
}

func savingsTests(home: String, expect: (Bool, String) -> Void) {
    func source(_ tool: Savings.Source.Tool, _ bytes: Int64, _ ease: Savings.Source.Ease) -> Savings.Source {
        Savings.Source(tool: tool, title: "", bytes: bytes, count: 1, ease: ease, note: "")
    }
    let ranked = Savings.rank([source(.models, 900, .careful), source(.installers, 5, .check), source(.captures, 50, .check),
                               source(.safeClean, 1, .easy), source(.holding, 0, .easy)])
    expect(ranked.map { $0.tool } == [.safeClean, .captures, .installers, .models], "savings: easy first, then size, empty left out")
    let day: (Int) -> Date = { Date(timeIntervalSince1970: Double($0) * 86_400) }
    let growing = Forecast.of(points: [(day(0), 0), (day(5), 5_000_000_000), (day(10), 10_000_000_000)], free: 100_000_000_000)
    expect(growing == .init(bytesPerDay: 1_000_000_000, daysLeft: 100), "forecast: a steady 1 GB a day")
    expect(Forecast.of(points: [(day(0), 5), (day(5), 5), (day(10), 5)], free: 100)?.daysLeft == nil, "forecast: no growth, no date")
    expect(Forecast.of(points: [(day(0), 1), (day(0), 2), (day(1), 3)], free: 1) == nil, "forecast: too little time says nothing")
}

func browserTests(home: String, expect: (Bool, String) -> Void) {
    let manifest = Data(#"{"name":"__MSG_appName__","permissions":["history","storage"],"host_permissions":["<all_urls>"]}"#.utf8)
    let messages = Data(#"{"AppName":{"message":"Demo Blocker"}}"#.utf8)
    let e = Browsers.parse(browser: "Chrome", id: "abc", manifest: manifest, messages: messages)
    expect(e?.name == "Demo Blocker" && e?.everySite == true && e?.extras == ["browsing history"], "extensions: name and reach are read")
    expect(Browsers.parse(browser: "Chrome", id: "abc", manifest: Data("x".utf8), messages: nil) == nil, "extensions: damaged file skipped")
    let folder = home + "/ext/Library/Application Support/Google/Chrome/Default/Extensions/abc/1.0"
    try! FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
    FileManager.default.createFile(atPath: folder + "/manifest.json", contents: Data(#"{"name":"Plain"}"#.utf8))
    expect(Browsers.extensions(home: home + "/ext").map { $0.name } == ["Plain"], "extensions: found in a profile")
    let blocked = Browsers.sections([], unreadable: ["Chrome"], hosts: nil, proxy: nil, dns: nil)[0].rows
    expect(blocked.map { $0.value } == ["Could not look"], "extensions: a blocked folder is not reported as empty")
    expect(Browsers.customHosts("##\n# comment\n127.0.0.1\tlocalhost\n::1 localhost\r\n255.255.255.255 broadcasthost\n1.2.3.4 bank.example\n")
           == ["1.2.3.4 bank.example"], "hosts file: only added lines")
    expect(Browsers.proxies("  HTTPEnable : 1\n  HTTPSEnable : 0\n") == ["Web (HTTP) proxy"], "proxy: only switched-on ones")
}

func backupAndSearchTests(expect: (Bool, String) -> Void) {
    expect(BackupBloat.excluded("[Excluded]  /a") == true && BackupBloat.excluded("[Included]  /a") == false
           && BackupBloat.excluded("error") == nil, "backup: exclusion answers are read")
    let report = Crashes.parse(fileName: "a.ips", head: #"{"app_name":"Spotlight","bug_type":"309","is_first_party":1}"#, date: Date(), path: "a")!
    expect(report.apple, "reports: Apple programs are recognised")
    let rows = Crashes.sections([report, report, report], unreadable: 0, days: 30)[0].rows
    expect(rows.first?.status == .info, "reports: repeated Apple crashes are not flagged as the user's problem")
    let spot = SpotlightStatus.sections(indexing: "/:\n\tIndexing enabled.", launched: false, reports: [report])[0].rows
    expect(spot[0].value == "On" && spot[1].status == .warning && spot.contains { $0.title.hasPrefix("Spotlight ·") }, "search status is summarised")
}

func checkupTests(home: String, expect: (Bool, String) -> Void) {
    // A remote with one commit more than the copy the app was "built" from.
    func run(_ folder: String, _ args: [String]) -> String {
        Probe.read("/usr/bin/git", ["-C", folder, "-c", "user.name=t", "-c", "user.email=t@t", "-c", "commit.gpgsign=false"] + args)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    }
    let remote = home + "/upd/remote", local = home + "/upd/local"
    try? FileManager.default.createDirectory(atPath: remote, withIntermediateDirectories: true)
    _ = run(remote, ["init", "-q", "-b", "main"])
    _ = run(remote, ["commit", "-q", "--allow-empty", "-m", "first"])
    _ = Probe.read("/usr/bin/git", ["clone", "-q", remote, local])
    let built = run(local, ["rev-parse", "HEAD"])
    expect(Updates.check(source: local, commit: built) == .upToDate, "updates: same version is up to date")
    _ = run(remote, ["commit", "-q", "--allow-empty", "-m", "Second change"])
    expect(Updates.check(source: local, commit: built) == .available(["Second change"]), "updates: a new commit is found")
    expect(Updates.check(source: home + "/upd/none", commit: built) != .upToDate
           && Updates.check(source: local, commit: "--evil") != .upToDate, "updates: missing folder or bad version is not 'up to date'")
    expect(Updates.buildInfo(["StorageLensSource": "/x", "StorageLensCommit": "abc1234"])?.source == "/x" && Updates.buildInfo([:]) == nil,
           "updates: build info is read")
    expect(!ClaudeClient.isClaude("/bin/ls") && !ClaudeClient.isClaude(home + "/missing/claude"), "advisor: only a program named claude runs")
    let machine = home + "/vm/Parallels/Test.pvm"
    try! FileManager.default.createDirectory(atPath: machine + "/harddisk.hdd", withIntermediateDirectories: true)
    for name in ["a.hds", "b.hds"] { FileManager.default.createFile(atPath: machine + "/harddisk.hdd/" + name, contents: Data(count: 600_000)) }
    expect(Hogs.find(home: home + "/vm", minimum: 1_000_000)[0].rows.contains { $0.title == "Parallels virtual machines: Test.pvm" && $0.note.hasPrefix("Has snapshots") },
           "hidden space: a virtual machine with snapshots says so")
    let ranked = FindNow.rank(["/h/Documents/my note.txt", "/h/Library/x/note", "/h/.cache/note", "/h/skip/note.txt",
                               "/Applications/Notes.app", "/Applications/Notes.app/Contents/note.png", "/h/note.pdf", "/h/note.pdf"],
                              text: "note", home: "/h", excluded: Exclusions(["/h/skip"]))
    expect(ranked.map { $0.path } == ["/Applications/Notes.app", "/h/note.pdf", "/h/Documents/my note.txt"],
           "find now: apps first, internals and excluded folders left out")
    expect(!FindNow.mayOpen("/h/run.command") && !FindNow.mayOpen("/bin/ls") && FindNow.mayOpen("/h/a.pdf") && FindNow.mayOpen("/Applications/Notes.app"),
           "find now: things that would run are not opened")
    expect(Health.pendingUpdates(nil).status == .unknown && Health.pendingUpdates(["LastUpdatesAvailable": 1, "RecommendedUpdates": [[String: Any]]()]).value == "None listed"
           && Health.pendingUpdates(["RecommendedUpdates": [["Display Name": "macOS X"]]]).value == "macOS X", "updates: pending ones are listed")
    expect(Health.disk("A", free: 5, total: 100, path: "/Volumes/A").status == .warning
           && Health.disk("A", free: 50, total: 100, path: "/Volumes/A").status == .good, "disks: a nearly full drive is flagged")
    let log = """
    2026-12-05 10:42:20 +0000 DarkWake            \tDarkWake from Deep Idle : due to x rtc/Maintenance Using BATT
    2026-12-05 11:06:48 +0000 Wake                \tWake from Deep Idle : due to smc lid/UserActivity Assertion
    2026-12-05 11:10:00 +0000 Wake Requests       \t[process=dasd]
    2026-11-01 11:06:48 +0000 Wake                \tWake from Deep Idle : due to lid
    """
    let woke = WakeHistory.section(log, now: ISO8601DateFormatter().date(from: "2026-12-05T12:00:00Z")!)
    expect(woke.rows.map { $0.title } == ["Lid opened", "Scheduled by macOS for background work"] && woke.rows.allSatisfy { $0.value == "1 time(s)" },
           "wake history: recent wake-ups are counted by cause, plans are not")
    try! FileManager.default.createDirectory(atPath: home + "/bin-home/.Trash", withIntermediateDirectories: true)
    FileManager.default.createFile(atPath: home + "/bin-home/.Trash/old", contents: Data(count: 100_000))
    expect(Savings.find(held: [], rules: Rulebook(home: home + "/bin-home"), running: [], excluded: Exclusions()).first { $0.tool == .trash }?.count == 1,
           "savings: the Trash is counted")
    let exported = MacReport.text([InsightSection("H", [Insight("Time Machine to MyDisk", "Backed up today", note: "secret note", status: .warning),
                                                       Insight("Open", "\(home)/x on Studio-Box")])],
                                  system: "Mac", builder: AdvicePrompt(rules: Rulebook(home: home), user: "someone"), computerNames: ["Studio-Box"])
    expect(!exported.contains("MyDisk") && !exported.contains("secret") && !exported.contains(home) && !exported.contains("Studio-Box"),
           "report export: disk name, notes, home path and computer name are left out")
    let downloads = home + "/arch/Downloads"
    try! FileManager.default.createDirectory(atPath: downloads + "/set", withIntermediateDirectories: true)
    for name in ["set.zip", "other.zip", "app.dmg"] { FileManager.default.createFile(atPath: downloads + "/" + name, contents: Data(count: 1_500_000)) }
    expect(Set(Installers.find(home: home + "/arch").map { ($0.path as NSString).lastPathComponent }) == ["set.zip", "app.dmg"],
           "installers: an unpacked archive is listed, another archive is not")
    let answer = NetworkCheck.ping("5 packets transmitted, 4 packets received, 20.0% packet loss\nround-trip min/avg/max/stddev = 1.0/12.5/20.0/1.0 ms")
    expect(answer.ms == 12.5 && answer.lost == 20 && NetworkCheck.ping("").ms == nil
           && NetworkCheck.gateway("   route to: default\n    gateway: 192.168.1.1\n") == "192.168.1.1"
           && NetworkCheck.wifi(rssi: -80, noise: -90, rate: 100).status == .warning
           && NetworkCheck.wifi(rssi: -45, noise: -90, rate: 800).status == .good, "network: ping, router and signal are read")
    var facts = SlowCheck.Facts()
    expect(SlowCheck.sections(facts)[0].rows.map { $0.status } == [.good], "slow: a quiet Mac reports nothing")
    facts.cpu = SlowCheck.usage(" 60.0 /Applications/A.app/Contents/MacOS/A\n 50.0 /Applications/A.app/Contents/Frameworks/H.app/Contents/MacOS/H\n 1.0 /usr/bin/idle")
    facts.memory.pressure = 4
    facts.total = 100
    facts.free = 5
    expect(facts.cpu.count == 1 && facts.cpu[0].name == "A" && SlowCheck.sections(facts)[0].rows.count == 3,
           "slow: busy app, memory and full disk are all named")
    func key(_ on: Bool, _ code: Int) -> [String: Any] { ["64": ["enabled": on, "value": ["parameters": [32, code, 1_048_576]]] as [String: Any]] }
    expect(SearchShortcut.row(nil).status == .unknown && SearchShortcut.row([:]).status == .info && SearchShortcut.row(key(false, 49)).status == .warning
           && SearchShortcut.row(key(true, 49)).value == "On (⌘Space)" && SearchShortcut.row(key(true, 3)).value.hasPrefix("Changed"),
           "search shortcut: default, off, on and changed are told apart")
    let listed = SystemExtensions.rows("2 extension(s)\n--- group\nenabled\tactive\tteamID\tbundleID (version)\tname\t[state]\n\t*\tAB\tx.y (1/1)\tDriver\t[activated waiting for user]\n*\t*\tCD\tn.e (1/1)\tFilter\t[activated enabled]")
    expect(listed.map { $0.title } == ["Driver", "Filter"] && listed.map { $0.status } == [.info, .good], "system extensions: list is read")
    expect(Crashes.parse(fileName: "a.diag", head: "Command: x\nPath: /usr/libexec/x\nEvent: cpu usage", date: Date(), path: "")?.apple == true
           && Crashes.parse(fileName: "a.diag", head: "Command: x\nPath: /usr/local/bin/x\nEvent: cpu usage", date: Date(), path: "")?.apple == false,
           "crashes: heavy-use reports of macOS programs are recognised by location")
    expect(SpotlightStatus.searchWindowRuns("/sbin/launchd\n/System/Applications/Siri AI.app/Contents/MacOS/Siri AI")
           && SpotlightStatus.searchWindowRuns("/System/Library/CoreServices/Spotlight.app/Contents/MacOS/Spotlight")
           && !SpotlightStatus.searchWindowRuns("/usr/libexec/spotlightknowledged.updater"),
           "search window: the Spotlight program or its macOS 27 replacement counts")
    let sections = [InsightSection("S", [Insight("fine", status: .good), Insight("bad", "7", status: .warning), Insight("?", status: .unknown)])]
    expect(Checkup.warnings(sections, area: .health).map { $0.title } == ["bad"], "attention: only warnings are listed")
    let fm = FileManager.default
    for path in ["git/work/.git", "git/Library/hidden/.git"] {
        try! fm.createDirectory(atPath: home + "/" + path, withIntermediateDirectories: true)
        fm.createFile(atPath: home + "/" + path + "/pack", contents: Data(count: 2_000_000))
    }
    expect(GitRepos.find(home: home + "/git", minimum: 1_000_000)[0].rows.map { $0.title } == ["work"], "git: histories found, Library skipped")
    func app(_ path: String, _ id: String) {
        try! fm.createDirectory(atPath: path + "/Contents", withIntermediateDirectories: true)
        (["CFBundleIdentifier": id] as NSDictionary).write(toFile: path + "/Contents/Info.plist", atomically: true)
    }
    app(home + "/copies/Apps/Demo.app", "x.demo")
    app(home + "/copies/Downloads/Demo 2.app", "x.demo")
    app(home + "/copies/Downloads/Other.app", "x.other")
    let list = [Uninstaller.info(home + "/copies/Apps/Demo.app")!]
    expect(AppInsights.copies(of: list, in: [home + "/copies/Downloads"]) == [list[0].path: [home + "/copies/Downloads/Demo 2.app"]],
           "apps: another copy of the same app is found")
}
