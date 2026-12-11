import SwiftUI
import AppKit
import StorageCore

extension Pane {
    /// Words people might type when looking for a tool.
    var keywords: String {
        switch self {
        case .overview: "start disk summary"
        case .savings: "clean full storage space free"
        case .holding: "restore undo trash delete moved"
        case .history: "log undo what happened"
        case .space: "system data other purgeable volume"
        case .hogs: "docker backup iphone virtual machine parallels mail messages whatsapp photos"
        case .search: "find file name video open app launcher spotlight"
        case .explorer: "pie chart sunburst folders"
        case .large: "big"
        case .grew: "growth forecast full compare"
        case .suggestions: "recommend"
        case .folders: "exclude include icloud google drive"
        case .clean: "cache logs one click junk"
        case .uninstall: "remove app leftovers"
        case .duplicates: "copies same files"
        case .similar: "photos pictures images burst"
        case .old: "unused years"
        case .projects: "node_modules developer build venv"
        case .models: "llm ollama lm studio hugging face"
        case .installers: "dmg pkg iso downloads"
        case .captures: "screen recording screenshot"
        case .icloud: "offload download cloud"
        case .snapshots: "time machine local"
        case .commands: "terminal brew docker npm git"
        case .health: "battery ssd filevault firewall backup temperature"
        case .security: "malware virus startup login agent"
        case .slow: "slow lag beachball hot fan sluggish performance"
        case .network: "internet wifi slow dns router connection offline"
        case .browsers: "extension adware proxy dns hosts chrome"
        case .privacy: "camera microphone screen recording full disk access accessibility"
        case .crashes: "freeze restart panic error"
        case .awake: "sleep wake overnight drain network port connection internet"
        case .activity: "cpu processor slow fan hot battery drain"
        case .backup: "time machine exclude large"
        case .spotlight: "search command space index"
        case .appInsights: "rosetta intel unused apps size"
        case .memory: "ram swap slow"
        case .advisor: "claude ai ask help"
        }
    }

    static func matching(_ text: String) -> [Pane] {
        let words = text.lowercased().split(separator: " ")
        return allCases.filter { pane in
            let all = (pane.rawValue + " " + pane.keywords).lowercased()
            return words.allSatisfy { all.contains($0) }
        }
    }
}

struct AttentionCard: View {
    @EnvironmentObject var model: Model
    @EnvironmentObject var tools: Tools

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Needs attention").bold()
                Spacer()
                if tools.checkingAttention { ProgressView().controlSize(.small) }
                Button("Save a report…") { save() }
                    .disabled(tools.checkingAttention)
                    .help("Health, speed, crash and search facts as a text file, without file names or your computer's name. Read it before sharing.")
                Button(tools.attention == nil ? "Check this Mac" : "Check again") { check() }
                    .disabled(tools.checkingAttention)
            }
            if let items = tools.attention {
                if items.isEmpty { Label("Nothing stands out in health, crashes, search and startup items.", systemImage: "checkmark.circle.fill").foregroundStyle(.green) }
                ForEach(items) { item in
                    HStack {
                        Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                        Text(item.title)
                        Text(item.value).foregroundStyle(.secondary)
                        Spacer()
                        Button("Details") { model.pane = pane(item.area) }.controlSize(.small)
                    }
                }
            } else {
                Text("A quick, read-only look at health, crashes, Spotlight and startup items.").font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(12)
        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 8))
    }

    private func pane(_ area: Checkup.Area) -> Pane {
        switch area {
        case .health: .health
        case .space: .savings
        case .crashes: .crashes
        case .security: .security
        case .search: .spotlight
        }
    }

    private func save() {
        tools.checkingAttention = true
        Task {
            let text = await Task.detached { MacReport.make() }.value
            tools.checkingAttention = false
            let panel = NSSavePanel()
            panel.nameFieldStringValue = "Mac report.txt"
            guard panel.runModal() == .OK, let url = panel.url else { return }
            do { try text.write(to: url, atomically: true, encoding: .utf8) }
            catch { model.message = Message(title: "Not saved", text: error.localizedDescription) }
        }
    }

    private func check() {
        tools.checkingAttention = true
        Task {
            let items = await Task.detached { Checkup.run() }.value
            tools.attention = items
            tools.checkingAttention = false
        }
    }
}
