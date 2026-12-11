import SwiftUI
import StorageCore

/// A request that is shown to the user and only sent after they agree.
struct PendingRequest: Identifiable {
    enum Kind {
        case items([(node: Node, facts: ItemFacts)])
        case report
        case diagnosis
    }
    let id = UUID()
    let kind: Kind
    let prompt: String
}

func color(_ safety: AdviceSafety) -> Color {
    switch safety {
    case .safe: .green
    case .caution: .orange
    case .keep: .red
    }
}

func label(_ safety: AdviceSafety) -> String {
    switch safety {
    case .safe: "safe to remove"
    case .caution: "check first"
    case .keep: "keep"
    }
}

extension Model {
    private func appInstalled(_ node: Node) -> Bool? {
        // Only a bundle identifier (com.company.app) can be looked up reliably.
        guard node.name.split(separator: ".").count >= 3 else { return nil }
        return NSWorkspace.shared.urlForApplication(withBundleIdentifier: node.name) != nil
    }

    func askClaude(about nodes: [Node]) {
        let builder = AdvicePrompt(rules: rules)
        let skip = Exclusions(excluded)
        var items: [(node: Node, facts: ItemFacts)] = []
        for node in nodes.prefix(20) where !skip.overlaps(node.path) {
            if let facts = builder.facts(id: items.count, node: node, appInstalled: appInstalled(node)) {
                items.append((node, facts))
            }
        }
        guard !items.isEmpty else {
            message = Message(title: "Nothing to ask", text: "Protected and excluded items are never sent to Claude.")
            return
        }
        pending = PendingRequest(kind: .items(items), prompt: builder.itemsPrompt(items.map { $0.facts }))
    }

    func askForReport() {
        pending = PendingRequest(kind: .report,
                                 prompt: AdvicePrompt(rules: rules).reportPrompt(volume: volume, analysis: analysis))
    }

    var reviewCandidates: [Node] {
        Array(analysis.reviewCandidates.filter { advice[$0.path] == nil }.prefix(10))
    }

    /// Runs the read-only checks, then shows what would be sent.
    func askAboutMac() {
        let builder = AdvicePrompt(rules: rules), question = macQuestion
        preparing = true
        Task {
            // Asking for the computer's name can take seconds, so it happens off the main thread too.
            let (sections, names) = await Task.detached {
                (Health.check().filter { $0.title != "Other connected disks" } + Crashes.check() + Array(Awake.check().prefix(1)),
                 [Host.current().localizedName, ProcessInfo.processInfo.hostName.components(separatedBy: ".").first]
                    .compactMap { $0 })
            }.value
            preparing = false
            pending = PendingRequest(kind: .diagnosis,
                                     prompt: builder.diagnosisPrompt(question: question, sections: sections, computerNames: names))
        }
    }

    func send(_ request: PendingRequest) {
        pending = nil
        guard let path = claudePath else {
            message = Message(title: "Claude Code not found", text: "Choose the claude program in the Advisor view.")
            return
        }
        let client = ClaudeClient(executable: path, model: claudeModel)
        asking = true
        advisorTask = Task {
            defer { asking = false }
            do {
                switch request.kind {
                case .diagnosis:
                    diagnosis = try await client.diagnose(request.prompt)
                case .report:
                    report = try await client.report(request.prompt)
                case .items(let items):
                    let answers = try await client.advise(request.prompt)
                    for answer in answers {
                        guard let item = items.first(where: { $0.facts.id == answer.id }) else { continue }
                        advice.save(answer, for: item.node.path, megabytes: item.facts.megabytes)
                    }
                    answered = items.map { Rulebook.logical($0.node.path) }
                }
                pane = .advisor
            } catch is CancellationError {
            } catch {
                message = Message(title: "No advice", text: error.localizedDescription)
            }
        }
    }

    func chooseClaude() {
        let panel = NSOpenPanel()
        panel.showsHiddenFiles = true
        panel.treatsFilePackagesAsDirectories = true
        panel.prompt = "Use"
        if panel.runModal() == .OK, let url = panel.url {
            if ClaudeClient.isClaude(url.path) { claudePath = url.path }
            else { message = Message(title: "Not Claude Code", text: "Choose the program named claude.") }
        }
    }
}

struct SendSheet: View {
    @EnvironmentObject var model: Model
    let request: PendingRequest

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Send this to Claude?").font(.title3).bold()
            Text("This is exactly what is sent: names, paths, sizes and check results. No file contents. Look for names you would rather not share. It counts against your Claude subscription limits.")
                .foregroundStyle(.secondary)
            ScrollView {
                Text(request.prompt).font(.system(.caption, design: .monospaced))
                    .textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading).padding(8)
            }
            .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 6))
            HStack {
                Spacer()
                Button("Cancel") { model.pending = nil }.keyboardShortcut(.cancelAction)
                Button("Send") { model.send(request) }
            }
        }
        .padding()
        .frame(width: 640, height: 480)
    }
}

struct AdvisorView: View {
    @EnvironmentObject var model: Model

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Text("Claude only gives advice. It cannot delete or change anything, and protected items stay protected whatever it says.")
                    .foregroundStyle(.secondary)
                HStack {
                    Button("Why is my disk full?") { model.askForReport() }
                    Button("Review big items") { model.askClaude(about: model.reviewCandidates) }
                        .disabled(model.reviewCandidates.isEmpty)
                    Spacer()
                    Picker("Model", selection: $model.claudeModel) {
                        Text("Sonnet").tag("sonnet")
                        Text("Opus").tag("opus")
                        Text("Haiku").tag("haiku")
                    }.fixedSize()
                }
                .disabled(model.result == nil || model.asking)
                if model.result == nil { Text("Scan first, so there is something to ask about.") }
                HStack {
                    Text(model.claudePath.map { "Claude Code: \($0)" } ?? "Claude Code was not found.")
                        .font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                    Button("Change…") { model.chooseClaude() }.controlSize(.small)
                    Button("Set up and test…") { model.setupPage = 2 }.controlSize(.small)
                }
                Divider()
                Text("Ask about this Mac").font(.headline)
                Text("Runs the health, crash and sleep checks, then shows you exactly what would be sent.")
                    .font(.caption).foregroundStyle(.secondary)
                HStack {
                    TextField("e.g. Why is my Mac slow? (optional)", text: $model.macQuestion).textFieldStyle(.roundedBorder)
                    Button(model.preparing ? "Checking…" : "Prepare…") { model.askAboutMac() }
                        .disabled(model.asking || model.preparing)
                }
                if let diagnosis = model.diagnosis { diagnosisView(diagnosis) }
                if let report = model.report { reportView(report) }
                let paths = model.answeredPaths
                if !paths.isEmpty {
                    Text("Advice on items").font(.headline)
                    ForEach(paths, id: \.self) { path in
                        if let stored = model.advice[path] { card(path, stored) }
                    }
                }
            }
            .padding(20)
        }
    }

    private func diagnosisView(_ diagnosis: Diagnosis) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(diagnosis.summary).textSelection(.enabled)
            ForEach(Array(diagnosis.findings.enumerated()), id: \.offset) { _, finding in
                VStack(alignment: .leading, spacing: 2) {
                    HStack {
                        Text(finding.title).bold()
                        Spacer()
                        Text(finding.urgency == "now" ? "Act now" : finding.urgency == "soon" ? "Soon" : "For information")
                            .foregroundStyle(finding.urgency == "now" ? .red : finding.urgency == "soon" ? .orange : .secondary)
                    }
                    Text(finding.detail).textSelection(.enabled)
                }
            }
        }
    }

    private func reportView(_ report: DiskReport) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Why your disk is full").font(.headline)
            Text(report.summary).textSelection(.enabled)
            if report.restartRecommended {
                Label("Claude suggests restarting your Mac.", systemImage: "restart.circle.fill").foregroundStyle(.blue)
            }
            ForEach(Array(report.steps.enumerated()), id: \.offset) { index, step in
                VStack(alignment: .leading, spacing: 3) {
                    HStack {
                        Text("\(index + 1). \(step.title)").bold()
                        Spacer()
                        Text(String(format: "about %.1f GB", step.gigabytes)).monospacedDigit()
                        Text(label(step.safety)).foregroundStyle(color(step.safety))
                    }
                    Text(step.detail).textSelection(.enabled)
                }
            }
        }
    }

    private func card(_ path: String, _ stored: StoredAdvice) -> some View {
        let a = stored.advice
        return VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text((path as NSString).abbreviatingWithTildeInPath).bold().lineLimit(1).truncationMode(.middle)
                    .textSelection(.enabled)
                Spacer()
                Text(label(a.safety)).foregroundStyle(color(a.safety))
            }
            Text(a.what)
            Text("If removed: \(a.ifDeleted)")
            if !a.howTo.isEmpty { Text("How: \(a.howTo)").textSelection(.enabled) }
            HStack {
                Text("Confidence: \(a.confidence) · \(stored.date.formatted(date: .abbreviated, time: .omitted)) · \(stored.megabytes) MB then")
                    .font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("Reveal in Finder") { model.reveal(path) }.controlSize(.small)
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 8))
    }
}
