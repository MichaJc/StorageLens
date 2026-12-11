import SwiftUI
import StorageCore

extension Tools {
    func loadMemory() {
        let running = NSWorkspace.shared.runningApplications
        let regular = Set(running.filter { $0.activationPolicy == .regular }.compactMap { $0.bundleURL?.path })
        let accessory = Set(running.filter { $0.activationPolicy == .accessory }.compactMap { $0.bundleURL?.path })
        // StorageLens is in front now, so use the app that owns the menu bar before it, if known.
        let front = NSWorkspace.shared.menuBarOwningApplication?.bundleURL?.path
        busy = "Reading memory use…"
        memoryTicks = []
        Task {
            let result = await Task.detached {
                (MemoryState.current(), MemoryAdvisor.apps(regular: regular, accessory: accessory, frontmost: front))
            }.value
            memory = result.0
            memoryApps = result.1
            busy = nil
        }
    }

    /// Asks ticked apps to quit normally, so they can offer to save. Nothing is force-quit.
    func quitTicked() {
        let paths = memoryTicks
        for app in NSWorkspace.shared.runningApplications where paths.contains(app.bundleURL?.path ?? "") {
            let asked = app.terminate()
            model.cleaner.history.add(.quit, app.bundleURL?.path ?? "", source: "Memory",
                                      failure: asked ? nil : "The app did not accept the request.")
        }
        memoryTicks = []
        busy = "Waiting for the apps to close…"
        Task {
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            loadMemory()
        }
    }
}

struct MemoryView: View {
    @EnvironmentObject var tools: Tools

    var body: some View {
        let ticked = tools.memoryApps.filter { tools.memoryTicks.contains($0.path) }
        ToolPage(note: "macOS fills free memory on purpose, so high use alone is fine. Closing apps helps when memory pressure is high or swap is large. Nothing is ticked for you, and apps are only asked to quit, never forced.") {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Button("Check memory") { tools.loadMemory() }
                    Spacer()
                    if !ticked.isEmpty {
                        Button("Quit \(ticked.count) app(s)…") { tools.confirmQuit = true }.buttonStyle(.borderedProminent)
                    }
                }
                if let m = tools.memory {
                    let level = m.pressure >= 4 ? "critical" : m.pressure >= 2 ? "high" : "normal"
                    Text("Pressure: \(level) · installed \(formatBytes(m.total)) · compressed \(formatBytes(m.compressed)) · swap used \(formatBytes(m.swapUsed))").bold()
                    if m.pressure == 1 && m.swapUsed > 4_000_000_000 {
                        Text("Pressure is normal now, but swap is large. A restart clears it.").foregroundStyle(.secondary)
                    }
                }
                List {
                    group("Suggested to close", .suggested)
                    group("Check first", .careful)
                    group("Other apps", .optional)
                    group("Background processes (not closed here)", .commandLine)
                    group("macOS (leave running)", .system)
                }
            }
        }
        .confirmationDialog("Quit \(ticked.map { $0.name }.joined(separator: ", "))?", isPresented: $tools.confirmQuit) {
            Button("Quit") { tools.quitTicked() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Save your work first. Quitting an app also stops any agent or task running inside it.")
        }
    }

    @ViewBuilder private func group(_ title: String, _ kind: MemoryApp.Kind) -> some View {
        let apps = tools.memoryApps.filter { $0.kind == kind }
        if !apps.isEmpty {
            Section(title) {
                ForEach(apps) { app in
                    HStack {
                        Tick(on: tools.memoryTicks.contains(app.path)) {
                            if tools.memoryTicks.remove(app.path) == nil { tools.memoryTicks.insert(app.path) }
                        }
                        .disabled(!app.canQuit)
                        VStack(alignment: .leading) {
                            Text(app.name).help(app.path)
                            Text(app.advice).font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Text(formatBytes(app.memory)).monospacedDigit()
                        RevealButton(path: app.path)
                    }
                }
            }
        }
    }
}
