import SwiftUI
import SnagCore

/// Pick where you work with an agent, and get what adds Snag there: the line or block itself, a button
/// that copies it, and where it goes. `fixed` pins the choice for an offline render.
struct AgentConnect: View {
    let executable: String
    var copied: String?
    var fixed: AgentClient?
    let copy: (AgentClient) -> Void
    @AppStorage("agentClient") private var stored = AgentClient.claudeCode.rawValue

    private var client: AgentClient { fixed ?? AgentClient(rawValue: stored) ?? .claudeCode }

    var body: some View {
        Picker("Where your agent runs", selection: Binding(get: { client }, set: { stored = $0.rawValue })) {
            ForEach(AgentClient.allCases) { Text($0.name).tag($0) }
        }
        VStack(alignment: .leading, spacing: 8) {
            Text(client.snippet(executable: executable))
                .font(Theme.label(11))
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityLabel(client.kind == .command ? "Command for \(client.name)" : "Config for \(client.name)")
            HStack(alignment: .firstTextBaseline) {
                Text(client.steps)
                    .font(.callout).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 12)
                Button(copied == client.rawValue ? "Copied" : client.copyLabel) { copy(client) }
            }
        }
    }
}

/// Settings: which model looks, how long he'll watch unattended, what counts as a snag, and what doesn't.
struct SettingsView: View {
    @ObservedObject var model: AppModel
    @AppStorage("model") private var modelAlias = ""
    @AppStorage("screenLimit") private var screenLimit = 40
    @AppStorage("watchAutomatically") private var watchAutomatically = false
    @AppStorage("handOverInTerminal") private var handOverInTerminal = false
    @AppStorage("agentSetUp") private var agentSetUp = false
    @AppStorage("agentsMayInspect") private var agentsMayInspect = true
    @AppStorage("agentScreenLimit") private var agentScreenLimit = AgentWork.defaultLimit
    @ObservedObject private var updater = Updater.shared
    @State private var copiedSetup: String?
    @State private var taste = ""
    @State private var savedTaste = ""
    @State private var tasteProblem: String?
    @State private var dismissed: [NotSnagStore.Entry] = []
    @State private var summing = false
    @State private var sumProblem: String?
    @State private var proposals: [Dismissals.Proposal]?
    @State private var chosen: Set<String> = []
    @State private var forgetting: Forgetting?
    @State private var added: Int?

    var body: some View {
        TabView {
            general.tabItem { Label("General", systemImage: "gearshape") }
            agents.tabItem { Label("Agents", systemImage: "wrench.and.screwdriver") }
            tasteTab.tabItem { Label("What's a snag", systemImage: "list.bullet.clipboard") }
            notSnagsTab.tabItem { Label("Not a snag", systemImage: "hand.thumbsdown") }
        }
        .frame(width: 560, height: 420)
        // Dark like the rest of the app.
        .preferredColorScheme(.dark)
    }

    private var general: some View {
        Form {
            Picker("Model", selection: $modelAlias) {
                Text("Claude Code's default").tag("")
                Text("Opus").tag("opus")
                Text("Sonnet").tag("sonnet")
                Text("Haiku").tag("haiku")
            }
            Text("Each screen is one Claude Code request on your own account. Smaller models are quicker and cheaper, and miss more.")
                .font(.callout).foregroundStyle(.secondary)

            Toggle("Inspect every new screen by himself when watching a window", isOn: $watchAutomatically)
            Text("Off: he sits on the window and inspects a screen when you click him. On: he looks at the window twice a second and inspects each new screen you land on, which can slow the app you're using. Takes effect the next time you watch a window.")
                .font(.callout).foregroundStyle(.secondary)

            Stepper("At most \(screenLimit) new screens at a time", value: $screenLimit, in: Preferences.screenLimitRange, step: 5)
            Text("Automatic watching pauses after this many new screens, and a big folder of screenshots goes on this many at a time, so nothing runs up usage while you're not looking.")
                .font(.callout).foregroundStyle(.secondary)

            LabeledContent("Decisions kept to test him against") {
                Text(RulingStore.tally(model.rulings.load())).foregroundStyle(.secondary)
            }
            Text("Each Fixed, Not a snag and \"He missed one\" is kept with its screenshot, so a change to his rules or model can be marked against what you decided.")
                .font(.callout).foregroundStyle(.secondary)

            LabeledContent("Project for \(model.job.displayName)") {
                HStack {
                    Text(projectName)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .help(model.job.projectFolder ?? "")
                    Button("Choose…") { model.chooseProject() }
                }
            }
            Text(handOverInTerminal
                 ? "Agents are told this is where the job's code is, and \"Hand to Claude Code\" opens Terminal here. Every job has its own."
                 : "Agents are told this is where the job's code is. Every job has its own.")
                .font(.callout).foregroundStyle(.secondary)

            if updater.isAvailable {
                Toggle("Check for updates automatically", isOn: Binding(get: { updater.automaticallyChecks },
                                                                        set: { updater.setAutomaticallyChecks($0) }))
            }
            LabeledContent(Updater.versionText) {
                if updater.isAvailable {
                    Button("Check Now…") { updater.checkNow() }.disabled(!updater.canCheck)
                }
            }
            Text(updater.statusLine)
                .font(.callout).foregroundStyle(.secondary)
        }
        .formStyle(.grouped)
    }

    /// Snag run as an MCP server is this same app, started with `--mcp`.
    private var executable: String { Bundle.main.executablePath ?? "/Applications/Snag.app/Contents/MacOS/Snag" }

    private var agents: some View {
        Form {
            Section("Connect an agent") {
                Text("Add Snag once to wherever you work with an agent. It can then fetch a job's snags, look at the screenshots and tell you what it fixed. Snag never edits code itself.")
                    .font(.callout).foregroundStyle(.secondary)
                AgentConnect(executable: executable, copied: copiedSetup) { client in
                    copySetup(client.snippet(executable: executable), as: client.rawValue)
                }
            }
            Section("Working by itself") {
                Toggle("Let an agent have him inspect screens and check its fixes", isOn: $agentsMayInspect)
                Text(agentsMayInspect
                     ? "A connected agent can ask him to capture and inspect a web page, or what a running simulator is showing, and to look again after it has fixed something, so a round runs without you carrying snags back and forth. You still rule on what's left. Each screen is a Claude Code call on your account."
                     : "An agent can read snags and report fixes. Capturing, inspecting and looking again stay with you.")
                    .font(.callout).foregroundStyle(.secondary)
                Stepper("At most \(agentScreenLimit) screens a job before you're asked", value: $agentScreenLimit, in: AgentWork.limitRange, step: 5)
                    .disabled(!agentsMayInspect)
                Text("About \(WebShot.costEstimate(screens: agentScreenLimit)) at most. After that he refuses the agent until you allow more on the job's snag list. Handing a job over starts the count again.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            Section("Handing over") {
                Picker("Hand over by", selection: $handOverInTerminal) {
                    Text("Copying a prompt for your agent").tag(false)
                    Text("Opening Claude Code in Terminal").tag(true)
                }
                Text(handOverInTerminal
                     ? "Opens Terminal in the job's project folder with the open snags as Claude Code's first message."
                     : "Copies one line naming the job. Paste it where your agent is working and it fetches the snags from Snag.")
                    .font(.callout).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }

    private func copySetup(_ text: String, as kind: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        agentSetUp = true
        copiedSetup = kind
        Task {
            try? await Task.sleep(for: .seconds(1.8))
            if copiedSetup == kind { copiedSetup = nil }
        }
    }

    private var tasteTab: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("He's told to look for these. Write them in your own words; one line per kind of fault works best.")
                .font(.callout).foregroundStyle(.secondary)
            TextEditor(text: $taste)
                .accessibilityLabel("What counts as a snag")
                .font(Theme.plain(12))
                .scrollContentBackground(.hidden)
                .padding(6)
                .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 6))
                .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Color(nsColor: .separatorColor)))
            if let tasteProblem {
                Text(tasteProblem).font(.callout).foregroundStyle(Theme.majorText)
            }
            HStack {
                Button("Use the built-in list") {
                    taste = Rubric.defaultTaste
                    saveTaste()
                }
                .disabled(taste == Rubric.defaultTaste && savedTaste == Rubric.defaultTaste)
                Spacer()
                Text(taste.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "Saving it empty goes back to the built-in list." : "")
                    .font(.callout).foregroundStyle(.secondary)
                Button("Save") { saveTaste() }
                    .keyboardShortcut("s")
                    .disabled(taste == savedTaste)
            }
        }
        .padding(20)
        .onAppear(perform: loadTaste)
        // Settings windows apply as you go: closing the window or switching tab keeps what was typed.
        .onDisappear { if taste != savedTaste { saveTaste() } }
    }

    private var projectName: String {
        guard let folder = model.job.projectFolder else { return "Not chosen" }
        let name = URL(fileURLWithPath: folder).lastPathComponent
        return Handoff.isFolder(folder) ? name : "\(name) (not there any more)"
    }

    private func loadTaste() {
        taste = model.taste.load()
        savedTaste = taste
    }

    /// Takes effect from the next screen he starts on.
    private func saveTaste() {
        do {
            try model.taste.save(taste)
            tasteProblem = nil
            loadTaste()
        } catch {
            tasteProblem = "Couldn't save: \(error.localizedDescription)"
        }
    }

    private var notSnagsTab: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Things you've told him aren't snags. He's only reminded of a job's own, the most recent \(Rubric.maxNotSnagsInPrompt), so he doesn't raise them there again. To teach him something for every job, sum them up into rules.")
                .font(.callout).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if dismissed.isEmpty {
                Text("Nothing yet. Press \"Not a snag\" on anything he raises that you don't agree with.")
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                if let proposals {
                    // The rules take the list's place while he chooses, so the window doesn't overflow.
                    ScrollView { proposed(proposals) }
                        .frame(maxHeight: .infinity)
                } else {
                List {
                    ForEach(NotSnagStore.grouped(dismissed), id: \.jobID) { group in
                        DisclosureGroup {
                            ForEach(Array(group.lines.enumerated()), id: \.offset) { _, line in
                                HStack(alignment: .top) {
                                    Text(line).font(Theme.plain(12)).fixedSize(horizontal: false, vertical: true)
                                    Spacer()
                                    Button("Forget") {
                                        try? model.notSnags.forget(line, jobID: group.jobID)
                                        dismissed = model.notSnags.entries()
                                    }
                                    .help("He may raise this again")
                                }
                            }
                        } label: {
                            HStack {
                                Text(group.name).font(Theme.plain(13, weight: .semibold))
                                Text("\(group.lines.count)").foregroundStyle(.secondary)
                                if group.jobID == nil {
                                    Text("from before jobs; he isn't reminded of these").font(.callout).foregroundStyle(.secondary)
                                }
                                Spacer()
                                Button("Forget all") { forgetting = Forgetting(jobID: group.jobID, name: group.name, count: group.lines.count) }
                                    .controlSize(.small)
                            }
                        }
                    }
                }
                .listStyle(.inset)
                .clipShape(RoundedRectangle(cornerRadius: 6))
                }
                HStack {
                    if let sumProblem {
                        Text(sumProblem).font(.callout).foregroundStyle(Theme.majorText).fixedSize(horizontal: false, vertical: true)
                    } else if let added {
                        Text("Added \(added) to What's a snag. He follows \(added == 1 ? "it" : "them") from the next inspection.")
                            .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    } else {
                        Text("Summing up is one Claude Code call, words only. Nothing changes until you choose.")
                            .font(.callout).foregroundStyle(.secondary)
                    }
                    Spacer()
                    if summing { ProgressView().controlSize(.small) }
                    Button(summing ? "Summing up…" : "Sum these up…") { sumUp() }
                        .disabled(summing || proposals != nil || dismissed.count < 2)
                        .help("Looks for general rules in what you've dismissed, for you to approve")
                }
            }
        }
        .padding(20)
        .onAppear { dismissed = model.notSnags.entries() }
        .confirmationDialog(forgetting.map { "Forget all \($0.count) dismissed on \($0.name)?" } ?? "",
                            isPresented: Binding(get: { forgetting != nil }, set: { if !$0 { forgetting = nil } }),
                            presenting: forgetting) { group in
            Button("Forget all", role: .destructive) {
                try? model.notSnags.forgetAll(jobID: group.jobID)
                dismissed = model.notSnags.entries()
            }
        } message: { _ in
            Text("He may raise them again. This can't be undone.")
        }
    }

    private struct Forgetting { var jobID: UUID?; var name: String; var count: Int }

    /// Rules found in the dismissals, for the owner to pick from. Only ticked ones are added.
    private func proposed(_ proposals: [Dismissals.Proposal]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            if proposals.isEmpty {
                Text("No general rule in these: each is about one thing on one screen.")
                    .font(.callout)
            } else {
                Text("Rules he could follow on every job. Tick the ones you agree with.")
                    .font(.callout.weight(.semibold))
                ForEach(proposals, id: \.rule) { proposal in
                    Toggle(isOn: Binding(get: { chosen.contains(proposal.rule) },
                                         set: { if $0 { chosen.insert(proposal.rule) } else { chosen.remove(proposal.rule) } })) {
                        VStack(alignment: .leading, spacing: 1) {
                            Text(proposal.rule).font(Theme.plain(12)).fixedSize(horizontal: false, vertical: true)
                            Text("From \(proposal.covers) of your dismissals").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
            }
            HStack {
                Spacer()
                Button(proposals.isEmpty ? "Close" : "Discard") { self.proposals = nil; chosen = [] }
                if !proposals.isEmpty {
                    Button(chosen.isEmpty ? "Add to What's a snag" : "Add \(chosen.count) to What's a snag") { addChosen(from: proposals) }
                        .disabled(chosen.isEmpty)
                        .keyboardShortcut(.defaultAction)
                }
            }
        }
        .padding(10)
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 6))
        .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Color(nsColor: .separatorColor)))
    }

    private func sumUp() {
        summing = true
        sumProblem = nil
        added = nil
        let lines = dismissed.map(\.line), taste = model.taste.load()
        Task {
            defer { summing = false }
            do {
                let found = try await Dismissals.ask(lines: lines, taste: taste, model: Preferences.model)
                proposals = found
                // Nothing is ticked for them: a rule that hides things should be a deliberate choice.
                chosen = []
            } catch {
                sumProblem = "Couldn't sum them up: \(error.localizedDescription)"
            }
        }
    }

    private func addChosen(from proposals: [Dismissals.Proposal]) {
        let rules = proposals.map(\.rule).filter(chosen.contains)
        do {
            try model.taste.save(Dismissals.adding(rules, to: model.taste.load()))
            loadTaste()
            added = rules.count
            self.proposals = nil
            chosen = []
        } catch {
            sumProblem = "Couldn't save the rules: \(error.localizedDescription)"
        }
    }
}
