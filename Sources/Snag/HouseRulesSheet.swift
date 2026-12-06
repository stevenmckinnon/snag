import SwiftUI
import SnagCore

/// The open job's house rules: what the owner says about its design, sent with its inspections.
/// Nothing is kept until Save, including lines brought in from a design document.
struct HouseRulesSheet: View {
    var job: Job
    var save: (String) -> Void
    var dismiss: () -> Void

    @State private var text: String
    @State private var reading: String?
    @State private var note: String?
    @State private var problem: String?
    @State private var work: Task<Void, Never>?
    @Environment(\.drawingToImage) private var drawingToImage

    /// `text`, `note` and `problem` are only for drawing the sheet to an image in a chosen state.
    init(job: Job, text: String? = nil, note: String? = nil, problem: String? = nil,
         save: @escaping (String) -> Void, dismiss: @escaping () -> Void) {
        self.job = job
        self.save = save
        self.dismiss = dismiss
        _text = State(initialValue: text ?? job.houseRules ?? "")
        _note = State(initialValue: note)
        _problem = State(initialValue: problem)
    }

    private var documents: [URL] { HouseRules.documents(in: job.projectFolder) }
    private var written: Int { HouseRules.count(text) }
    private var changed: Bool { HouseRules.kept(text) != job.houseRules }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            Divider().overlay(Theme.rule)
            form
            Divider().overlay(Theme.rule)
            footer
        }
        .frame(width: 520)
        .background(Theme.paper)
        // The paper is light whatever the window is, so the editor's cursor and selection must be too.
        .environment(\.colorScheme, .light)
        .onDisappear { work?.cancel() }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text("HOUSE RULES")
                .font(Theme.label(11, weight: .bold))
                .kerning(1.6)
                .foregroundStyle(Theme.inkDim)
            Text(job.displayName)
                .font(Theme.body(15, weight: .semibold))
                .foregroundStyle(Theme.ink)
                .lineLimit(1)
        }
        .padding(.horizontal, 16)
        .padding(.top, 18)
        .padding(.bottom, 12)
    }

    private var form: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("He only sees the screen, so he can't tell what you meant. Say what is deliberate on this job, and how it is meant to look, one line each. He's told this on every inspection of this job and no other.")
                .font(Theme.body(12))
                .foregroundStyle(Theme.inkDim)
                .fixedSize(horizontal: false, vertical: true)
            editor
                .font(Theme.body(13))
                .foregroundStyle(Theme.ink)
                .frame(height: 220)
                .background(Theme.ink.opacity(0.05), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(Theme.ink.opacity(0.18), lineWidth: 1))
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                status
                Spacer(minLength: 8)
                Text(written > HouseRules.maxLines
                     ? "\(written) LINES · ONLY THE FIRST \(HouseRules.maxLines) ARE SENT"
                     : "\(written) OF \(HouseRules.maxLines) LINES")
                    .font(Theme.label(10, weight: .semibold))
                    .kerning(1)
                    .foregroundStyle(written > HouseRules.maxLines ? Theme.major : Theme.inkDim)
                    .fixedSize()
            }
        }
        .padding(16)
    }

    /// A real editor in the app; plain text when drawing to an image, where editors come out empty.
    @ViewBuilder private var editor: some View {
        if drawingToImage {
            Text(text.isEmpty ? Self.example : text)
                .foregroundStyle(text.isEmpty ? Theme.inkDim : Theme.ink)
                .padding(10)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        } else {
            ZStack(alignment: .topLeading) {
                TextEditor(text: $text)
                    .scrollContentBackground(.hidden)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 8)
                    .disabled(reading != nil)
                    .accessibilityLabel("House rules for \(job.displayName)")
                    .onChange(of: text) { _, _ in problem = nil }
                if text.isEmpty {
                    Text(Self.example)
                        .foregroundStyle(Theme.inkDim.opacity(0.8))
                        .padding(10)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
        }
    }

    static let example = """
    The hero heading overlaps the photo on purpose.
    Figures inside the product mockup are sample data.
    Cards and buttons share one corner radius.
    """

    @ViewBuilder private var status: some View {
        if let reading {
            HStack(spacing: 6) {
                ProgressView().controlSize(.small)
                Text("Reading \(reading)…")
            }
            .font(Theme.body(12))
            .foregroundStyle(Theme.ink)
        } else if let problem {
            Text(problem).font(Theme.body(12)).foregroundStyle(Theme.major)
                .fixedSize(horizontal: false, vertical: true)
        } else if let note {
            Text(note).font(Theme.body(12)).foregroundStyle(Theme.ink)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var footer: some View {
        HStack(spacing: 8) {
            importer
                .disabled(reading != nil)
            Spacer()
            Button(reading == nil ? "Cancel" : "Stop") {
                if reading == nil { dismiss() } else { stop() }
            }
            .buttonStyle(PaperButtonStyle(prominent: false))
            .keyboardShortcut(.cancelAction)
            Button("Save") {
                save(text)
                dismiss()
            }
            .buttonStyle(PaperButtonStyle(prominent: true))
            .disabled(reading != nil || !changed)
            .help("Keep these for \(job.displayName). They count from the next screen he inspects.")
        }
        .padding(12)
    }

    private static let importHelp = "Copies what matters from a design document into the box, for you to check and save. A long one is summed up by one Claude Code call. He never reads the file again by himself."

    /// One found document: a button for it. Several: a menu. Either way, any file can be chosen.
    @ViewBuilder private var importer: some View {
        if let only = documents.first, documents.count == 1 {
            Button("Import from \(only.lastPathComponent)") { read(only) }
                .buttonStyle(PaperButtonStyle(prominent: false))
                .help(Self.importHelp)
            Button("Other file…") { choose() }
                .buttonStyle(PaperButtonStyle(prominent: false))
                .help(Self.importHelp)
        } else if documents.count > 1 {
            Menu("Import from…") {
                ForEach(documents, id: \.self) { file in
                    Button(file.path.replacingOccurrences(of: (job.projectFolder ?? "") + "/", with: "")) { read(file) }
                }
                Divider()
                Button("Choose a file…") { choose() }
            }
            .menuStyle(.button)
            .buttonStyle(PaperButtonStyle(prominent: false))
            .fixedSize()
            .help(Self.importHelp)
        } else {
            Button("Import from a file…") { choose() }
                .buttonStyle(PaperButtonStyle(prominent: false))
                .help(Self.importHelp)
        }
    }

    private func choose() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.message = "Choose a design document for \(job.displayName). What matters in it is copied in for you to check."
        panel.prompt = "Import"
        if let folder = job.projectFolder, Handoff.isFolder(folder) { panel.directoryURL = URL(fileURLWithPath: folder) }
        guard panel.runModal() == .OK, let url = panel.url else { return }
        read(url)
    }

    private func read(_ file: URL) {
        let name = file.lastPathComponent, existing = text, model = Preferences.model
        problem = nil
        note = nil
        reading = name
        work = Task {
            do {
                let lines = try await HouseRules.importing(file, existing: existing, model: model)
                guard !Task.isCancelled else { return }
                text = HouseRules.adding(lines, to: text)
                note = lines.isEmpty
                    ? "Nothing in \(name) that isn't here already."
                    : "Added \(lines.count) from \(name). Check them, then save."
            } catch is CancellationError {
            } catch {
                if !Task.isCancelled { problem = error.localizedDescription }
            }
            if !Task.isCancelled { reading = nil }
        }
    }

    private func stop() {
        work?.cancel()
        work = nil
        reading = nil
        note = "Stopped. Nothing was added."
    }
}
