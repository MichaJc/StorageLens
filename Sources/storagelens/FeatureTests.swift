import Foundation
import StorageCore

/// Checks of the newer features. Everything stays inside the fixture folder.
func featureTests(home: String, cleaner: Cleaner, expect: (Bool, String) -> Void) {
    let fm = FileManager.default
    func file(_ relative: String, bytes: Int = 1000) {
        let path = home + "/" + relative
        try! fm.createDirectory(atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        fm.createFile(atPath: path, contents: Data(count: bytes))
    }
    scanStoreTests(home: home, file: file, expect: expect)
    modelTests(home: home, cleaner: cleaner, file: file, expect: expect)
    projectTests(home: home, file: file, expect: expect)
    extraTests(home: home, cleaner: cleaner, file: file, expect: expect)
}

private func scanStoreTests(home: String, file: (String, Int) -> Void, expect: (Bool, String) -> Void) {
    let store = ScanStore(folder: URL(fileURLWithPath: home + "/store"))
    file("grow/inner/big", 11_000_000)
    let first = Scanner.scan(home + "/grow")!
    try! store.save(first, excluded: [], date: Date(timeIntervalSince1970: 1000))
    let loaded = store.load()
    expect(loaded?.result.root.size == first.root.size && loaded?.result.root.path == first.root.path, "a saved scan loads again")
    expect(loaded?.result.root.children.first?.children.first?.path == home + "/grow/inner/big", "loaded paths are the same")
    file("grow/inner/new", 120_000_000)
    try! store.save(Scanner.scan(home + "/grow")!, excluded: [], date: Date(timeIntervalSince1970: 2000))
    let all = store.summaries()
    expect(all.count == 2 && all[0].comparable(with: all[1]), "two comparable summaries")
    let changes = ScanStore.changes(from: all[0], to: all[1])
    expect(changes.map { $0.path } == [home + "/grow/inner/new"], "growth is reported once, at the deepest item")
    try! store.save(first, excluded: ["/x"], date: Date(timeIntervalSince1970: 3000))
    expect(!store.summaries()[2].comparable(with: all[1]), "different exclusions are not compared")
}

private func modelTests(home: String, cleaner: Cleaner, file: (String, Int) -> Void, expect: (Bool, String) -> Void) {
    let fm = FileManager.default
    let base = home + "/.ollama/models/manifests/registry.ollama.ai/library/demo"
    try! fm.createDirectory(atPath: base, withIntermediateDirectories: true)
    for (tag, own, size) in [("a", "sha256:aa", 100), ("b", "sha256:bb", 200)] {
        let json = "{\"layers\":[{\"digest\":\"sha256:shared\",\"size\":1000},{\"digest\":\"\(own)\",\"size\":\(size)}]}"
        fm.createFile(atPath: base + "/" + tag, contents: Data(json.utf8))
    }
    file(".ollama/models/manifests/.DS_Store", 10)
    file(".cache/huggingface/hub/models--org--thing/blobs/x", 2_000_000)
    try! fm.createDirectory(atPath: home + "/.cache/huggingface/hub/models--org--thing/snapshots/1", withIntermediateDirectories: true)
    try! fm.createSymbolicLink(atPath: home + "/.cache/huggingface/hub/models--org--thing/snapshots/1/w", withDestinationPath: "../../blobs/x")
    file(".lmstudio/models/pub/model/w.gguf", 3_000_000)
    let models = ModelStore.all(home: home)
    let a = models.first { $0.name == "demo:a" }
    expect(a?.size == 1100 && a?.frees == 100, "Ollama: shared files are not counted as freed")
    let hf = models.first { $0.name == "org/thing" }
    expect((hf?.size ?? 0) >= 2_000_000 && (hf?.size ?? 0) < 3_000_000, "Hugging Face: links are not counted twice")
    expect(models.contains { $0.name == "pub/model" }, "LM Studio: one entry per model folder")
    do { try cleaner.check(home + "/.lmstudio/models/pub/model", running: ["LM Studio"]); expect(false, "refused") }
    catch { expect(true, "a model is not moved while LM Studio runs") }
    try! ModelStore.removeOllama(a!, executable: "/usr/bin/true", cleaner: cleaner, source: "model-test")
    do { try ModelStore.removeOllama(a!, executable: "/usr/bin/false", cleaner: cleaner, source: "model-test"); expect(false, "failure is reported") }
    catch { expect(true, "a failing ollama command is reported") }
    expect(cleaner.history.entries().filter { $0.source == "model-test" }.count == 2, "model removals are recorded")
}

private func projectTests(home: String, file: (String, Int) -> Void, expect: (Bool, String) -> Void) {
    file("code/web/node_modules/p/index.js", 2_000_000)
    file("code/web/package.json", 10)
    file("code/plain/build/photo", 2_000_000)
    file("code/plain/target/data", 2_000_000)
    let later = Calendar.current.date(byAdding: .month, value: 9, to: Date())!
    let found = Projects.find(home: home, olderThanMonths: 6, now: later)
    expect(found.map { $0.path } == [home + "/code/web/node_modules"], "only folders with a project marker are offered")
    expect(Projects.find(home: home, olderThanMonths: 6).isEmpty, "recently changed projects are left alone")
    // Recent work in a folder that only happens to be called "build" counts as a change.
    let old = Date(timeIntervalSinceNow: -400 * 86_400)
    file("code/app/node_modules/p/index.js", 2_000_000)
    file("code/app/package.json", 10)
    file("code/app/src/build/today.js", 10)
    try! FileManager.default.setAttributes([.modificationDate: old], ofItemAtPath: home + "/code/app/package.json")
    expect(!Projects.find(home: home, olderThanMonths: 6).contains { $0.project == home + "/code/app" },
           "a recent file in a folder named build keeps the project off the list")
    expect(Projects.find(home: home, olderThanMonths: 6, excluded: Exclusions([home + "/code"]), now: later).isEmpty,
           "excluded folders are not searched")
}

private func extraTests(home: String, cleaner: Cleaner, file: (String, Int) -> Void, expect: (Bool, String) -> Void) {
    expect(Snapshots.date(of: "com.apple.TimeMachine.2026-12-01-101500.local") == "2026-12-01-101500", "snapshot date is read")
    expect(Snapshots.date(of: "com.apple.os.update-ABC") == nil, "other snapshots are not offered")
    do { try Snapshots.delete("com.apple.os.update-ABC", cleaner: cleaner, source: "snap-test", executable: "/usr/bin/true"); expect(false, "refused") }
    catch { expect(true, "an update snapshot is refused") }
    try! Snapshots.delete("com.apple.TimeMachine.2026-12-01-101500.local", cleaner: cleaner, source: "snap-test", executable: "/usr/bin/true")
    expect(cleaner.history.entries().filter { $0.source == "snap-test" }.count == 2, "snapshot actions are recorded")
    expect(CloudDownloads.mayRemove(ubiquitous: true, uploaded: true, uploading: false, conflicts: false), "uploaded file qualifies")
    expect(!CloudDownloads.mayRemove(ubiquitous: true, uploaded: nil, uploading: false, conflicts: false)
           && !CloudDownloads.mayRemove(ubiquitous: true, uploaded: false, uploading: false, conflicts: false), "unknown or not uploaded does not")
    file("Library/Mobile Documents/x/local", 100)
    do { try CloudDownloads.remove(CloudFile(path: home + "/Library/Mobile Documents/x/local", size: 100), cleaner: cleaner, source: "cloud-test"); expect(false, "refused") }
    catch { expect(true, "a file iCloud does not confirm is left alone") }
    file("Downloads/setup.dmg", 2_000_000)
    file("Downloads/photo.jpg", 2_000_000)
    expect(Installers.find(home: home).map { $0.path } == [home + "/Downloads/setup.dmg"], "only installers are listed")
}
