import SwiftUI
import SnagCore

/// Settings: which model looks, how long he'll watch unattended, what counts as a snag, and what doesn't.
struct SettingsView: View {
    @ObservedObject var model: AppModel
    @AppStorage("model") private var modelAlias = ""
    @AppStorage("screenLimit") private var screenLimit = 40
    @AppStorage("watchAutomatically") private var watchAutomatically = false
    @State private var taste = ""
    @State private var savedTaste = ""
    @State private var tasteProblem: String?
    @State private var notSnags: [String] = []

    var body: some View {
        TabView {
            general.tabItem { Label("General", systemImage: "gearshape") }
            tasteTab.tabItem { Label("What's a snag", systemImage: "list.bullet.clipboard") }
            notSnagsTab.tabItem { Label("Not a snag", systemImage: "hand.thumbsdown") }
        }
        .frame(width: 560, height: 420)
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

            Stepper("At most \(screenLimit) new screens at a time", value: $screenLimit, in: 5...200, step: 5)
            Text("Automatic watching pauses after this many new screens, and a big folder of screenshots goes on this many at a time, so nothing runs up usage while you're not looking.")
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
            Text("\"Hand to Claude Code\" opens Claude Code in this folder for the job that's open. Every job has its own.")
                .font(.callout).foregroundStyle(.secondary)
        }
        .formStyle(.grouped)
    }

    private var tasteTab: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("He's told to look for these. Write them in your own words; one line per kind of fault works best.")
                .font(.callout).foregroundStyle(.secondary)
            TextEditor(text: $taste)
                .accessibilityLabel("What counts as a snag")
                .font(.system(size: 12))
                .scrollContentBackground(.hidden)
                .padding(6)
                .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 6))
                .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Color(nsColor: .separatorColor)))
            if let tasteProblem {
                Text(tasteProblem).font(.callout).foregroundStyle(Theme.major)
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
            Text("Things you've told him aren't snags. He's shown the most recent \(Rubric.maxNotSnagsInPrompt) on every inspection.")
                .font(.callout).foregroundStyle(.secondary)
            if notSnags.isEmpty {
                Text("Nothing yet. Press \"Not a snag\" on anything he raises that you don't agree with.")
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List {
                    ForEach(Array(notSnags.enumerated()), id: \.offset) { index, line in
                        HStack(alignment: .top) {
                            Text(line).font(.system(size: 12)).fixedSize(horizontal: false, vertical: true)
                            Spacer()
                            Button("Forget") {
                                try? model.notSnags.forget(line)
                                notSnags = model.notSnags.load()
                            }
                            .help("He may raise this sort of thing again")
                        }
                    }
                }
                .listStyle(.inset)
                .clipShape(RoundedRectangle(cornerRadius: 6))
            }
        }
        .padding(20)
        .onAppear { notSnags = model.notSnags.load() }
    }
}
