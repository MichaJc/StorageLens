import SwiftUI
import AppKit
import StorageCore

final class GuideState: ObservableObject {
    @Published var fullDiskAccess = SetupGuide.hasFullDiskAccess()
    @Published var testing = false
    @Published var testResult: (ok: Bool, text: String)?
}

/// Shown on first launch and from Help > Setup Guide. Changes nothing on the Mac by itself.
struct SetupGuide: View {
    static let doneKey = "setupDone"
    @EnvironmentObject var model: Model
    @AppStorage(MenuBarSetting.on) private var menuBar = false
    @AppStorage(Model.checkUpdatesKey) private var checkUpdates = true
    @StateObject private var state = GuideState()
    private var fullDiskAccess: Bool { state.fullDiskAccess }

    private let pages = ["Welcome", "Full Disk Access", "Claude", "Your space", "Cleaning", "This Mac", "Done"]
    private var page: Int { model.setupPage ?? 0 }

    /// The permission database can only be read with Full Disk Access.
    static func hasFullDiskAccess() -> Bool {
        FileManager.default.isReadableFile(atPath: NSHomeDirectory() + "/Library/Application Support/com.apple.TCC/TCC.db")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                ForEach(pages.indices, id: \.self) { i in
                    Capsule().fill(i <= page ? Color.accentColor : Color.secondary.opacity(0.25)).frame(height: 4)
                }
            }
            .padding([.horizontal, .top], 24)
            Text("Step \(page + 1) of \(pages.count): \(pages[page])").font(.caption).foregroundStyle(.secondary)
                .padding(.horizontal, 24).padding(.top, 8)
            ScrollView {
                VStack(alignment: .leading, spacing: 14) { content }
                    .frame(maxWidth: .infinity, alignment: .leading).padding(24)
            }
            Divider()
            HStack {
                Button("Skip setup") { finish() }.buttonStyle(.link)
                Spacer()
                if page > 0 { Button("Back") { model.setupPage = page - 1 } }
                if page < pages.count - 1 {
                    Button("Continue") { model.setupPage = page + 1 }.keyboardShortcut(.defaultAction)
                } else {
                    Button("Start using StorageLens") { finish() }.keyboardShortcut(.defaultAction)
                }
            }
            .padding(16)
        }
        .frame(width: 620, height: 520)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            state.fullDiskAccess = SetupGuide.hasFullDiskAccess()
        }
    }

    @ViewBuilder private var content: some View {
        switch page {
        case 0: welcome
        case 1: access
        case 2: claude
        case 3: tour("chart.pie.fill", "See where your space goes", [
            (Pane.overview, "Used and free space, what waits in Holding, and a quick check of this Mac. Press Scan (⌘R) first."),
            (.savings, "Everything the tools could free, easiest first, with a button to each tool."),
            (.space, "Explains \"System Data\": other volumes, snapshots, swap and purgeable space."),
            (.hogs, "Large things in places people rarely look, such as virtual machines and phone backups."),
            (.search, "Find files and apps by name, even when the Spotlight window does not open."),
            (.grew, "Compares saved scans and tells you when the disk would be full."),
        ])
        case 4: tour("wand.and.stars", "Clean up without risk", [
            (Pane.holding, "Everything you remove lands here first. Restore it, or delete it for good when you are sure."),
            (.clean, "Caches and logs that apps rebuild on their own."),
            (.uninstall, "Removes apps together with their leftover files."),
            (.duplicates, "Duplicate files; at least one copy is always kept."),
            (.projects, "node_modules and build folders of projects you no longer work on."),
            (.models, "Local AI models from Ollama, LM Studio and Hugging Face."),
            (.history, "A record of every move, restore and deletion."),
        ])
        case 5: tour("heart.text.square.fill", "Understand your Mac", [
            (Pane.slow, "The usual reasons a Mac feels slow, right now."),
            (.network, "Where a slow connection is: Wi-Fi, router or internet."),
            (.health, "Battery, disk, backup and protection in one place."),
            (.security, "What starts by itself, and whether it is signed."),
            (.privacy, "Which apps may use the camera, microphone or screen."),
            (.crashes, "Crashes and restarts in the last 30 days."),
        ])
        default: done
        }
    }

    private var welcome: some View {
        VStack(alignment: .leading, spacing: 14) {
            Label("Welcome to StorageLens", systemImage: "internaldrive.fill").font(.title).bold()
            Text("StorageLens shows what fills your disk, helps you clean it safely and explains what your Mac is doing.")
            promise("eye", "Looking only reads", "Scans and checks never change anything.")
            promise("tray.full", "Nothing is deleted without you", "Removed items wait in Holding until you delete them there.")
            promise("lock.shield", "Your data stays here", "No account and no uploads. Claude is optional, and you see everything before it is sent.")
            promise("clock.arrow.circlepath", "Nothing runs in the background", "No login item and no changes to your system settings.")
        }
    }

    private var access: some View {
        VStack(alignment: .leading, spacing: 14) {
            Label("Full Disk Access", systemImage: "lock.open.fill").font(.title2).bold()
            Text("Without it, macOS hides parts of your home folder: Mail, Messages, Safari and other apps' data. Their sizes then count as \"unknown\", and the Permissions and Browsers checks cannot look.")
            Text("StorageLens uses the access only to measure and read; it never sends file contents anywhere.").foregroundStyle(.secondary)
            status(fullDiskAccess, fullDiskAccess ? "StorageLens has Full Disk Access." : "Not granted yet.")
            if !fullDiskAccess {
                Text("1. Open the settings below.\n2. Turn on StorageLens. If it is not listed, press + and choose it in Applications.\n3. macOS asks to quit StorageLens: choose Later, then reopen it when you are done with this guide.")
                    .fixedSize(horizontal: false, vertical: true)
                HStack {
                    Button("Open Full Disk Access settings") {
                        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles")!)
                    }
                    Button("Check again") { state.fullDiskAccess = SetupGuide.hasFullDiskAccess() }
                }
            }
            Text("You can skip this and grant it later.").font(.caption).foregroundStyle(.secondary)
        }
    }

    private var claude: some View {
        VStack(alignment: .leading, spacing: 14) {
            Label("Connect Claude (optional)", systemImage: "bubble.left.and.text.bubble.right.fill").font(.title2).bold()
            Text("Claude can explain unknown folders and suggest where to free space. StorageLens uses the Claude Code app on your Mac with your Claude subscription. No API key is needed or stored.")
            Text("Before anything is sent you see the exact text: names, paths and sizes, never file contents. Your name, home folder and computer name are hidden. Claude gets no tools and cannot change anything.")
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if let path = model.claudePath {
                status(true, "Claude Code found: \((path as NSString).abbreviatingWithTildeInPath)")
            } else {
                status(false, "Claude Code is not installed, or not in a usual place.")
                Text("To install it, run this in Terminal, then run `claude` once to log in:").fixedSize(horizontal: false, vertical: true)
                command("curl -fsSL https://claude.ai/install.sh | bash")
            }
            HStack {
                Button(model.claudePath == nil ? "Look again" : "Find again") {
                    model.claudePath = ClaudeClient.findExecutable()
                    state.testResult = nil
                }
                Button("Choose the program…") { model.chooseClaude(); state.testResult = nil }
                Picker("Model", selection: $model.claudeModel) {
                    Text("Sonnet").tag("sonnet")
                    Text("Opus").tag("opus")
                    Text("Haiku").tag("haiku")
                }.fixedSize()
            }
            HStack {
                Button(state.testing ? "Testing…" : "Test the connection") { test() }
                    .disabled(model.claudePath == nil || state.testing)
                if state.testing { ProgressView().controlSize(.small) }
            }
            Text("The test sends one short sentence with no data about your Mac. It counts against your subscription like any message.")
                .font(.caption).foregroundStyle(.secondary)
            if let result = state.testResult {
                status(result.ok, result.text)
                if !result.ok {
                    Text("If it says you are not logged in, run `claude` in Terminal and log in, then test again.")
                        .font(.caption).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    private var done: some View {
        VStack(alignment: .leading, spacing: 14) {
            Label("You are ready", systemImage: "checkmark.seal.fill").font(.title2).bold()
            Text("Start with a scan: press Scan in the toolbar (⌘R). It only reads and takes a few minutes for the whole disk.")
            status(fullDiskAccess, fullDiskAccess ? "Full Disk Access granted" : "Full Disk Access not granted (some sizes will be unknown)")
            status(model.claudePath != nil, model.claudePath != nil ? "Claude Code found" : "Claude not connected (optional)")
            Toggle("Warn me in the menu bar when free space is low", isOn: $menuBar)
            Text("While on, StorageLens keeps running after you close its window. It never starts at login.")
                .font(.caption).foregroundStyle(.secondary)
            Toggle("Check for updates when StorageLens opens", isOn: $checkUpdates)
            Text("At most once a day it asks GitHub, through git, whether there is a newer version. It never installs anything by itself. You can also use StorageLens > Check for Updates.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Text("This guide is in Help > Setup Guide whenever you need it.").foregroundStyle(.secondary)
        }
    }

    private func tour(_ icon: String, _ title: String, _ items: [(Pane, String)]) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Label(title, systemImage: icon).font(.title2).bold()
            ForEach(items, id: \.0) { pane, text in
                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: pane.icon).foregroundStyle(Color.accentColor).frame(width: 22)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(pane.rawValue).bold()
                        Text(text).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer()
                    Button("Show me") { model.pane = pane; finish() }.controlSize(.small)
                }
            }
        }
    }

    private func promise(_ icon: String, _ title: String, _ text: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: icon).font(.title3).foregroundStyle(Color.accentColor).frame(width: 26)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).bold()
                Text(text).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func status(_ ok: Bool, _ text: String) -> some View {
        Label(text, systemImage: ok ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
            .foregroundStyle(ok ? .green : .orange).fixedSize(horizontal: false, vertical: true)
    }

    private func command(_ text: String) -> some View {
        HStack {
            Text(text).font(.system(.body, design: .monospaced)).textSelection(.enabled)
            Spacer()
            Button("Copy") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(text, forType: .string)
            }
        }
        .padding(8).background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 6))
    }

    private func test() {
        guard let path = model.claudePath else { return }
        let client = ClaudeClient(executable: path, model: model.claudeModel)
        state.testing = true
        Task {
            do {
                _ = try await client.check()
                state.testResult = (true, "Connected. Claude answered.")
            } catch {
                state.testResult = (false, error.localizedDescription)
            }
            state.testing = false
        }
    }

    private func finish() {
        UserDefaults.standard.set(true, forKey: SetupGuide.doneKey)
        model.setupPage = nil
    }
}
