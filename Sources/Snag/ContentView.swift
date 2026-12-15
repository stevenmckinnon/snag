import SwiftUI
import SnagCore
import UniformTypeIdentifiers
import ImageIO

struct ContentView: View {
    @ObservedObject var model: AppModel
    @ObservedObject var watcher: Watcher
    /// The snag the owner is writing in, if any: the form is on the snag list, its place on the stage.
    @StateObject private var draft: SnagDraft
    @State private var dropTargeted = false
    @Environment(\.openWindow) private var openWindow
    @Environment(\.undoManager) private var undo
    @Environment(\.renderPreview) private var preview

    init(model: AppModel, draft: SnagDraft = SnagDraft()) {
        self.model = model
        self.watcher = model.watcher
        _draft = StateObject(wrappedValue: draft)
    }

    var body: some View {
        VStack(spacing: 0) {
            HeaderBar(model: model, watcher: watcher, addWeb: { model.inspectAWebPage() }, watch: { model.watchAWindow() })
            if let banner = model.readOnlyBanner ?? preview.banner {
                ReadOnlyBanner(text: banner)
            }
            SetupCard(model: model)
            HStack(spacing: 0) {
                // The list of jobs stays out of the way until there is a job to list.
                if model.book.jobs.count > 1 || !model.job.isBlank {
                    Sidebar(model: model)
                        .frame(width: 240)
                }
                if model.round.rooms.isEmpty {
                    EmptySite(model: model, targeted: dropTargeted, addWeb: { model.inspectAWebPage() }, watch: { model.watchAWindow() })
                } else {
                    StageView(model: model, draft: draft)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    ClipboardView(model: model, draft: draft)
                        .frame(width: 348)
                        .padding(.trailing, 16)
                        .padding(.top, 6)
                        .padding(.bottom, 16)
                }
            }
        }
        .background(BlueprintBackground())
        .ignoresSafeArea(.container, edges: .top)
        // An empty toolbar with no background: it only makes the title bar as tall as the header, so
        // the window's own buttons sit level with him. The scene hides the title bar itself.
        .toolbar { ToolbarItem(placement: .principal) { Color.clear.frame(width: 1, height: 1).accessibilityHidden(true) } }
        .toolbarBackground(.hidden, for: .windowToolbar)
        .onDrop(of: [.fileURL], isTargeted: $dropTargeted) { providers in
            drop(providers)
            return true
        }
        .sheet(isPresented: $model.capturingWeb) {
            WebCaptureSheet(onCaptured: { model.addWebCaptures($0, site: $1, origins: $2) },
                            started: { model.webCaptureStarted() }, ended: { model.webCaptureEnded() },
                            dismiss: { model.capturingWeb = false })
        }
        .sheet(isPresented: $model.editingHouseRules) {
            HouseRulesSheet(job: model.job, save: { model.saveHouseRules($0) }, dismiss: { model.editingHouseRules = false })
        }
        .sheet(isPresented: $model.pickingWindow) {
            WindowPickerSheet(onPick: { entry in
                model.pickingWindow = false
                model.startWatching(entry)
            }, dismiss: { model.pickingWindow = false })
        }
        .frame(minWidth: 1020, minHeight: 640)
        .onAppear {
            model.reopenWindow = { openWindow(id: "main") }
            // Rulings are undone with the window's own Edit › Undo.
            model.adoptUndoManager(undo)
        }
        .onChange(of: undo.map(ObjectIdentifier.init)) { _, _ in model.adoptUndoManager(undo) }
        // A snag being written in is about the screen it was started on.
        // The form is open on the shown screen exactly when the model says a snag is being added: each
        // screen keeps its own draft, so moving away and back loses nothing.
        .onChange(of: model.selectedRoom) { _, room in syncAdding(room) }
        .onChange(of: draft.drafts) { _, _ in syncAdding(model.selectedRoom) }
        .onChange(of: model.addingSnag) { _, adding in
            let open = draft.isOpen(on: model.selectedRoom)
            if adding, !open, let room = model.room, model.canAddSnag {
                // Asked for from outside (the Snags menu): open the form on the shown screen.
                model.selectedSnag = nil
                draft.start(on: room.id)
            } else if adding, !open {
                model.addingSnag = false
            } else if !adding, open, let room = model.selectedRoom {
                draft.close(on: room)
            }
        }
        // Menu shortcuts work only while this window is in front.
        .focusedSceneValue(\.snagMainWindow, true)
    }

    private func syncAdding(_ room: Room.ID?) {
        let open = draft.isOpen(on: room)
        if model.addingSnag != open { model.addingSnag = open }
    }

    /// Everything dropped at once is added together, in the order it was dragged, so duplicates across
    /// the drop are caught and one note says what was left out.
    private func drop(_ providers: [NSItemProvider]) {
        let collected = DroppedURLs(count: providers.count)
        let group = DispatchGroup()
        for (index, provider) in providers.enumerated() {
            group.enter()
            _ = provider.loadObject(ofClass: URL.self) { url, _ in
                if let url, url.isFileURL { collected.set(url, at: index) }
                group.leave()
            }
        }
        group.notify(queue: .main) {
            let urls = collected.urls
            Task { @MainActor in model.addPicked(urls) }
        }
    }
}

/// File URLs arriving from a drop, on whatever thread each provider answers on.
private final class DroppedURLs: @unchecked Sendable {
    private let lock = NSLock()
    private var slots: [URL?]

    init(count: Int) { slots = Array(repeating: nil, count: count) }

    func set(_ url: URL, at index: Int) {
        lock.lock(); slots[index] = url; lock.unlock()
    }

    var urls: [URL] {
        lock.lock(); defer { lock.unlock() }
        return slots.compactMap { $0 }
    }
}

// MARK: Header: the inspector, what he has to say, and where screens come from

struct HeaderBar: View {
    @ObservedObject var model: AppModel
    @ObservedObject var watcher: Watcher
    var addWeb: () -> Void
    var watch: () -> Void
    @State private var confirmingStartOver = false
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        // He walks along the header's bottom line; everything else hangs level with the window's buttons.
        HStack(alignment: .bottom, spacing: 14) {
            HeaderSnail(busy: model.round.isInspecting || !model.rechecking.isEmpty,
                        open: model.round.openCount, failed: model.round.failedCount > 0 || model.problem != nil,
                        signedOff: model.signedOff, says: model.says)
            SpeechBubble(text: model.problem ?? model.notice ?? model.says, isProblem: model.problem != nil,
                         dismiss: model.problem != nil || model.notice != nil ? { model.dismissMessage() } : nil,
                         claimsEscape: !model.addingSnag)
                .padding(.bottom, 10)
            Spacer(minLength: 12)
            HStack(spacing: 4) {
                if !model.round.rooms.isEmpty || watcher.window != nil {
                    if model.canStopInspecting {
                        Button("Stop inspecting", systemImage: "stop.fill") { model.stopInspecting() }
                            .buttonStyle(ChalkButtonStyle(quiet: true))
                            .help("Stop inspecting this job's screens. Nothing found so far is lost, and no more calls are made until you carry on.")
                            .accessibilityLabel("Stop inspecting")
                    }
                    if model.isHeld {
                        Button("Carry on (\(model.heldCount))", systemImage: "play.fill") { model.carryOnInspecting() }
                            .buttonStyle(ChalkButtonStyle(quiet: true))
                            .help("Inspect the \(model.heldCount == 1 ? "screen" : "\(model.heldCount) screens") stopped before he looked")
                            .accessibilityLabel("Carry on inspecting \(model.heldCount) \(model.heldCount == 1 ? "screen" : "screens")")
                    }
                    watchControl
                        .padding(.trailing, 6)
                    Menu {
                        Button("Screenshots…", systemImage: "photo.on.rectangle") { model.choose() }
                        Button("Running simulators", systemImage: "iphone") { model.captureSimulators() }
                        Button("A web page…", systemImage: "globe") { addWeb() }
                    } label: {
                        Label("Add screens", systemImage: "plus")
                    }
                    .menuStyle(.button)
                    .buttonStyle(ChalkButtonStyle(quiet: true))
                    .fixedSize()

                    Button("Start over", systemImage: "arrow.counterclockwise") { confirmingStartOver = true }
                        .buttonStyle(ChalkButtonStyle(quiet: true))
                        .confirmationDialog(model.startOverTitle, isPresented: $confirmingStartOver) {
                            Button("Clear this job's screens", role: .destructive) { model.startOver() }
                        } message: {
                            Text("This clears every screen on this job and its snag list. Other jobs and your \"not a snag\" decisions are kept.")
                        }
                }
            }
            // Each control on one line: the speech bubble gives way first.
            .lineLimit(1)
            .fixedSize()
            .padding(.bottom, 13)
        }
        .padding(.leading, Theme.windowButtonsWidth + 10)
        .padding(.trailing, 16)
        .padding(.top, 8)
        .frame(minHeight: Theme.headerHeight, alignment: .bottom)
        .background(Theme.headerFill)
        .overlay(alignment: .bottom) { Rectangle().fill(Theme.line(contrast)).frame(height: 1) }
    }

    @ViewBuilder private var watchControl: some View {
        if let window = watcher.window {
            HStack(spacing: 8) {
                Circle().fill(isPaused ? Theme.minor : Theme.tape).frame(width: 7, height: 7)
                Text(watchLine(window.app))
                    .font(Theme.body(12, weight: .medium))
                    .foregroundStyle(Theme.chalk)
                    .lineLimit(1)
                if isPaused && watcher.pausedForPermission {
                    Button("Open Settings") { WindowCapture.openSettings() }
                        .buttonStyle(.plain)
                        .font(Theme.body(12, weight: .semibold))
                        .foregroundStyle(Theme.tape)
                        .help("Allow Screen Recording for Snag there, then quit and reopen Snag")
                    if Bundle.main.bundlePath.hasSuffix(".app") {
                        Button("Reopen Snag") { model.reopenSnag() }
                            .buttonStyle(.plain)
                            .font(Theme.body(12, weight: .semibold))
                            .foregroundStyle(Theme.tape)
                            .help("Once Screen Recording is on for Snag, it has to quit and open again before macOS lets it record. Your jobs are kept.")
                    }
                }
                if isPaused && watcher.canCarryOn {
                    Button("Carry on") { watcher.resume() }
                        .buttonStyle(.plain)
                        .font(Theme.body(12, weight: .semibold))
                        .foregroundStyle(Theme.tape)
                }
                Button("Stop") { model.stopWatching() }
                    .buttonStyle(.plain)
                    .font(Theme.body(12, weight: .semibold))
                    .foregroundStyle(Theme.chalk)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(Theme.tape.opacity(0.16), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(Theme.tape.opacity(0.5), lineWidth: 1))
            .help(pauseReason ?? (watcher.automatic ? "He takes a screenshot each time this window settles on a new screen" : "Click him on that window to inspect the screen that's up"))
        } else {
            Button("Watch a window", systemImage: "eye") { watch() }
                .buttonStyle(ChalkButtonStyle(prominent: true))
        }
    }

    private var pauseReason: String? {
        if case .paused(let reason) = watcher.state { return reason }
        return nil
    }

    private var isPaused: Bool { pauseReason != nil }

    /// What the pill says. Without Screen Recording he can't see the window, and says that, not just "paused".
    private func watchLine(_ app: String) -> String {
        if isPaused && watcher.pausedForPermission { return "Screen Recording is off" }
        return isPaused ? "Paused on \(app)" : "Watching \(app)"
    }
}

/// Why nothing is being saved, for as long as that holds. Not dismissible: it stays true until Snag is
/// updated, reopened, or a save works.
struct ReadOnlyBanner: View {
    var text: String
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(Theme.plain(11, weight: .semibold))
                .foregroundStyle(Theme.minor)
                .accessibilityHidden(true)
            Text(text)
                .font(Theme.body(12, weight: .medium))
                .foregroundStyle(Theme.chalk)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 7)
        .background(Theme.warningStrip)
        .overlay(alignment: .bottom) { Rectangle().fill(Theme.line(contrast)).frame(height: 1) }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Changes aren't being saved. \(text)")
    }
}

/// What the owner has to do before he can inspect: get Claude Code, sign it in, or say go once
/// they've seen what an inspection costs. Sits under the header, on paper, until it's dealt with.
struct SetupCard: View {
    @ObservedObject var model: AppModel
    @Environment(\.renderPreview) private var preview

    var body: some View {
        // He isn't interrupted while he's showing his sample.
        if !model.sampleIsPlaying, let card = FirstRun.card(for: model.setup) {
            paper(card) {
                switch model.setup {
                case .noClaudeCode:
                    Button("Copy install command") { model.copyInstallCommand() }
                        .buttonStyle(PaperButtonStyle(prominent: true))
                        .help("Copies Anthropic's installer line: \(FirstRun.installCommand)")
                    Button("Installation guide") { model.openInstallGuide() }
                        .buttonStyle(PaperButtonStyle(prominent: false))
                        .help("Opens Claude Code's setup guide in your browser")
                case .signedOut:
                    Button("Open Terminal to sign in") { model.signInInTerminal() }
                        .buttonStyle(PaperButtonStyle(prominent: true))
                        .help("Opens Terminal and runs: claude auth login")
                case .ready:
                    EmptyView()
                }
                Button("Check again") { model.checkSetup(asked: true) }
                    .buttonStyle(PaperButtonStyle(prominent: false))
            }
        } else if model.awaitingGoAhead || preview.goAhead, model.setup == .ready {
            let screens = model.waitingForGoAhead
            paper(FirstRun.goAhead(screens: screens, limit: Preferences.screenLimit)) {
                Button(FirstRun.notNow) { model.declineCost() }
                    .buttonStyle(PaperButtonStyle(prominent: false))
                    .help("Nothing is sent. The screens wait, stopped, until you carry on.")
                Button(FirstRun.goAheadButton(screens: screens)) { model.agreeToCost() }
                    .buttonStyle(PaperButtonStyle(prominent: true))
                    // The add-a-snag form has Return while it is open.
                    .keyboardShortcut(model.addingSnag ? nil : .defaultAction)
                    .help("He won't ask again")
            }
        }
    }

    private func paper(_ card: FirstRun.Card, @ViewBuilder buttons: () -> some View) -> some View {
        HStack(alignment: .center, spacing: 20) {
            VStack(alignment: .leading, spacing: 4) {
                Text(card.title)
                    .font(Theme.body(14, weight: .semibold))
                    .foregroundStyle(Theme.ink)
                Text(card.body)
                    .font(Theme.body(12))
                    .foregroundStyle(Theme.inkDim)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            }
            .accessibilityElement(children: .combine)
            Spacer(minLength: 0)
            HStack(spacing: 8) { buttons() }
                .fixedSize()
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .background(Theme.paper, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Theme.paperEdge, lineWidth: 1))
        .shadow(color: .black.opacity(0.25), radius: 8, y: 3)
        .padding(.horizontal, 16)
        .padding(.top, 12)
        .padding(.bottom, 4)
    }
}

/// The snail in the header, acting out what's going on: inspecting, pleased with a clean round, caught
/// out by a poke, nodding off when nothing has happened for a while. Still when Reduce Motion is on.
struct HeaderSnail: View {
    var busy: Bool
    var open: Int
    /// A look that went wrong is nothing to be pleased about.
    var failed: Bool
    var signedOff: Bool
    var says: String

    /// A mood that lasts a moment and then gives way to the standing one.
    @State private var passing: SnailMood?
    @State private var dozing = false
    @State private var change = 0

    private var mood: SnailMood {
        if busy { return .looking }
        if let passing { return passing }
        if dozing { return .dozing }
        return signedOff ? .pleased : .idle
    }

    var body: some View {
        SnailView(pixel: 3, mood: mood)
            .contentShape(Rectangle())
            .onTapGesture { pass(.hiding, for: 1.4) }
            .onChange(of: busy) { _, busy in
                // He's just finished a look: say so with his whole body.
                if !busy, open > 0 { pass(.found, for: 2.5) } else if !busy, !failed { pass(.pleased, for: 2.5) }
            }
            .onChange(of: says) { _, _ in stir() }
            .task(id: change) {
                // Nothing said or done for a minute and a half: he nods off until something is.
                try? await Task.sleep(for: .seconds(90))
                if !Task.isCancelled { dozing = true }
            }
    }

    private func stir() {
        dozing = false
        change += 1
    }

    private func pass(_ mood: SnailMood, for seconds: Double) {
        stir()
        passing = mood
        Task {
            try? await Task.sleep(for: .seconds(seconds))
            if passing == mood { passing = nil }
        }
    }
}

struct SpeechBubble: View {
    var text: String
    var isProblem: Bool
    /// Set when the bubble holds a message rather than his own line, so it can be put away.
    var dismiss: (() -> Void)? = nil
    /// Escape puts the message away, unless something else on screen (the add-a-snag form) has it.
    var claimsEscape = true

    private var fill: Color { isProblem ? Theme.problemPaper : Theme.paper }

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Text(text)
                .font(Theme.body(13, weight: .medium))
                .foregroundStyle(Theme.ink)
                .lineLimit(4)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
                .accessibilityLabel(isProblem ? "Problem: \(text)" : "Inspector: \(text)")
            if let dismiss {
                Button(action: dismiss) {
                    Image(systemName: "xmark").font(Theme.dismissGlyph).foregroundStyle(Theme.inkDim)
                        .frame(width: 24, height: 24)
                        .contentShape(Rectangle())
                }
                .padding(.vertical, -5)
                .padding(.trailing, -6)
                .buttonStyle(.plain)
                .keyboardShortcut(claimsEscape ? .cancelAction : nil)
                .help("Dismiss")
                .accessibilityLabel("Dismiss message")
            }
        }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(fill, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(alignment: .leading) {
                // The tail, pointing back at him.
                Rectangle()
                    .fill(fill)
                    .frame(width: 9, height: 9)
                    .rotationEffect(.degrees(45))
                    .offset(x: -4)
            }
            .frame(maxWidth: 480, alignment: .leading)
            .accessibilityElement(children: .contain)
    }
}

/// A button drawn on the blueprint. The main one is tape blue; the others are quiet until pointed at.
struct ChalkButtonStyle: ButtonStyle {
    var prominent = false
    /// No outline: for the header, where a row of boxes would crowd him.
    var quiet = false

    func makeBody(configuration: Configuration) -> some View {
        Face(configuration: configuration, prominent: prominent, quiet: quiet)
    }

    private struct Face: View {
        let configuration: Configuration
        var prominent: Bool
        var quiet: Bool
        @Environment(\.isEnabled) private var enabled
        @State private var hovering = false

        private var shape: RoundedRectangle { RoundedRectangle(cornerRadius: 8, style: .continuous) }

        private var fill: Color {
            if prominent { return Theme.tape.opacity(configuration.isPressed ? 0.75 : (hovering ? 1 : 0.9)) }
            if configuration.isPressed { return Theme.chalkFillPressed }
            if hovering { return Theme.chalkFillHover }
            return quiet ? .clear : Theme.chalkFill
        }

        var body: some View {
            configuration.label
                .font(Theme.body(12, weight: prominent ? .semibold : .medium))
                .foregroundStyle(prominent ? Theme.blueprintDeep : Theme.chalk)
                .padding(.horizontal, 11)
                .padding(.vertical, 6)
                .background(fill, in: shape)
                .overlay(shape.strokeBorder(Theme.chalk.opacity(prominent || quiet ? 0 : 0.28), lineWidth: 1))
                .opacity(enabled ? 1 : 0.4)
                .contentShape(Rectangle())
                .onHover { hovering = $0 }
        }
    }
}

// MARK: Empty site: four ways to show him round

struct EmptySite: View {
    @ObservedObject var model: AppModel
    var targeted: Bool
    var addWeb: () -> Void
    var watch: () -> Void
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        VStack(spacing: 22) {
            VStack(spacing: 8) {
                Text("Nothing to inspect yet")
                    .font(Theme.body(11, weight: .medium))
                    .foregroundStyle(Theme.dimChalk(contrast))
                Text("Show him round your app")
                    .font(Theme.body(26, weight: .semibold))
                    .foregroundStyle(Theme.chalk)
                Text("He looks at each screen, stickers what he'd send back, and writes you a snag list.")
                    .font(Theme.body(14))
                    .foregroundStyle(Theme.dimChalk(contrast))
                    .multilineTextAlignment(.center)
            }
            Grid(horizontalSpacing: 12, verticalSpacing: 12) {
                GridRow {
                    SourceTile(icon: "eye", title: "Watch a window", detail: "He sits on your app's window. Click him to inspect the screen that's up.", action: watch)
                    SourceTile(icon: "photo.on.rectangle", title: "Screenshots", detail: "Choose files or a folder, or drop them anywhere here.", action: model.choose)
                }
                GridRow {
                    SourceTile(icon: "globe", title: "A web page", detail: "He loads it at phone, tablet and desktop sizes.", action: addWeb)
                    SourceTile(icon: "iphone", title: "Running simulators", detail: "One screenshot of each, as they are right now.", action: model.captureSimulators)
                }
            }
        }
        .padding(36)
        .frame(maxWidth: 640)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(style: StrokeStyle(lineWidth: 1.5, dash: [7, 6]))
                .foregroundStyle(targeted ? Theme.tape : Theme.chalk.opacity(0.3))
        )
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(.bottom, 40)
    }
}

struct SourceTile: View {
    var icon: String
    var title: String
    var detail: String
    var action: () -> Void
    @State private var hovering = false
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        Button(action: action) {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: icon)
                    .font(Theme.plain(17, weight: .medium))
                    .foregroundStyle(Theme.tape)
                    .frame(width: 24, height: 22)
                VStack(alignment: .leading, spacing: 3) {
                    Text(title)
                        .font(Theme.body(14, weight: .semibold))
                        .foregroundStyle(Theme.chalk)
                    Text(detail)
                        .font(Theme.body(12))
                        .foregroundStyle(Theme.dimChalk(contrast))
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
            }
            .padding(14)
            .frame(maxWidth: .infinity, minHeight: 76, alignment: .topLeading)
            .background(Color.white.opacity(hovering ? 0.12 : 0.06), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Theme.tileStroke(contrast), lineWidth: 1))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .accessibilityLabel(title)
        .accessibilityHint(detail)
    }
}

// MARK: Sidebar: every job, with the open one's screens under it

struct Sidebar: View {
    @ObservedObject var model: AppModel
    /// Size groups that have been folded away, as "job/size".
    @State private var collapsed: Set<String> = []
    /// The open job's screens folded away under its name, so every job can be shut at once.
    @AppStorage("sidebarOpenJobFolded") private var folded = false
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("JOBS")
                    .font(Theme.label(11, weight: .semibold))
                    .kerning(1.4)
                    .foregroundStyle(Theme.dimChalk(contrast))
                Spacer()
                Button { model.newJob() } label: {
                    Image(systemName: "plus")
                        .font(Theme.plain(12, weight: .semibold))
                        .foregroundStyle(Theme.chalk)
                        .frame(width: 26, height: 26)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(model.job.isBlank)
                .opacity(model.job.isBlank ? 0.35 : 1)
                .help("New job")
                .accessibilityLabel("New job")
            }
            .padding(.leading, 18)
            .padding(.trailing, 12)
            .padding(.top, 10)
            Scroller {
                LazyStack(spacing: 2) {
                    ForEach(model.book.jobs) { job in
                        let open = job.id == model.book.openID
                        JobRow(model: model, job: job, open: open, folded: open && folded) {
                            // The open job folds and unfolds; any other opens, unfolded.
                            if open { folded.toggle() } else { folded = false; model.openJob(job.id) }
                        }
                        if open, !folded {
                            screens
                                .padding(.bottom, 8)
                        }
                    }
                }
                .padding(.horizontal, 10)
                .padding(.bottom, 16)
            }
        }
        .frame(maxHeight: .infinity, alignment: .top)
        .background(Theme.panelFill)
        .overlay(alignment: .trailing) { Rectangle().fill(Theme.line(contrast)).frame(width: 1) }
        // A job opened from anywhere else (a new job, an agent's screens) shows its screens.
        .onChange(of: model.book.openID) { _, _ in folded = false }
    }

    /// The open job's screens, hung under its name.
    @ViewBuilder private var screens: some View {
        if model.round.rooms.isEmpty {
            Text("No screens yet")
                .font(Theme.body(12))
                .foregroundStyle(Theme.dimChalk(contrast))
                .padding(.leading, 26)
                .padding(.vertical, 4)
        } else {
            LazyStack(spacing: 4) {
                let groups = ScreenGroups(model.round.rooms)
                ForEach(groups.loose) { row($0) }
                ForEach(groups.sized, id: \.size) { group in
                    let key = "\(model.book.openID)/\(group.size.rawValue)"
                    let shut = collapsed.contains(key)
                    Button {
                        if shut { collapsed.remove(key) } else { collapsed.insert(key) }
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: shut ? "chevron.right" : "chevron.down")
                                .font(Theme.plain(8, weight: .bold))
                                .frame(width: 9)
                            Text(group.size.title)
                            Spacer(minLength: 4)
                            Text(group.summary)
                        }
                        .font(Theme.body(11, weight: .medium))
                        .foregroundStyle(Theme.dimChalk(contrast))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 5)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("\(group.size.title) screens, \(group.summary)")
                    .accessibilityValue(shut ? "Collapsed" : "Expanded")
                    if !shut {
                        ForEach(group.rooms) { row($0) }
                    }
                }
            }
            .padding(.leading, 8)
            .padding(.top, 2)
        }
    }

    private func row(_ room: Room) -> some View {
        // A button, so the list can be used from the keyboard and VoiceOver.
        Button {
            model.selectedRoom = room.id
            model.selectedSnag = nil
        } label: {
            RoomRow(room: room, selected: room.id == model.selectedRoom)
        }
        .buttonStyle(.plain)
        .contextMenu {
            if room.hasFailed {
                Button("Try Again") { model.retry(room.id) }
            }
            Button("Look Again") { model.recheck(room.id) }
                .disabled(room.openSnags.isEmpty || room.state != .done || model.rechecking.contains(room.id))
            Button("Show in Finder") {
                NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: room.imagePath)])
            }
            Divider()
            Button("Remove from Job", role: .destructive) { model.remove(room.id) }
        }
    }
}

/// One job in the sidebar. Clicking it opens the job; what can be done with it is under the dots.
struct JobRow: View {
    @ObservedObject var model: AppModel
    var job: Job
    var open: Bool
    /// The open job with its screens folded away.
    var folded = false
    var press: () -> Void
    @State private var hovering = false
    @Environment(\.colorSchemeContrast) private var contrast

    private var count: Int { job.round.openCount }
    /// Still inspecting: how far he has got.
    private var inspecting: Bool { !job.round.rooms.isEmpty && job.round.inspectedCount < job.round.rooms.count }

    var body: some View {
        HStack(spacing: 4) {
            Button(action: press) {
                HStack(spacing: 7) {
                    Image(systemName: open && !folded ? "chevron.down" : "chevron.right")
                        .font(Theme.plain(9, weight: .bold))
                        .foregroundStyle(Theme.dimChalk(contrast))
                        .frame(width: 10)
                    Text(job.displayName)
                        .font(Theme.body(13, weight: open ? .semibold : .medium))
                        .foregroundStyle(open ? Theme.chalk : Theme.chalk.opacity(0.82))
                        .lineLimit(1)
                        .truncationMode(.tail)
                    Spacer(minLength: 4)
                    if open, inspecting {
                        Text("\(job.round.inspectedCount) of \(job.round.rooms.count)")
                            .font(Theme.body(11, weight: .medium))
                            .foregroundStyle(Theme.dimChalk(contrast))
                            .accessibilityLabel("\(job.round.inspectedCount) of \(job.round.rooms.count) screens inspected")
                    } else if count > 0 {
                        Text("\(count)")
                            .font(Theme.label(10, weight: .semibold))
                            .foregroundStyle(Theme.chalk)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1)
                            .background(Color.white.opacity(0.12), in: Capsule())
                            .accessibilityLabel("\(count) open \(count == 1 ? "snag" : "snags")")
                    }
                }
                .padding(.leading, 8)
                .padding(.vertical, 7)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(open ? .isSelected : [])
            .accessibilityValue(open ? (folded ? "Collapsed" : "Expanded") : "")
            .help(open ? (folded ? "Show this job's screens" : "Hide this job's screens") : "Open this job")
            Menu { actions } label: {
                Image(systemName: "ellipsis")
                    .font(Theme.plain(12, weight: .semibold))
                    .foregroundStyle(Theme.chalk)
                    .frame(width: 26, height: 26)
                    .contentShape(Rectangle())
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .fixedSize()
            // Kept in the layout so the row doesn't shift, and reachable from the keyboard.
            .opacity(hovering || open ? 1 : 0)
            .help("Rename, choose a project folder, write house rules or delete")
            .accessibilityLabel("Actions for \(job.displayName)")
            .padding(.trailing, 4)
        }
        .background(open ? Color.white.opacity(0.1) : (hovering ? Color.white.opacity(0.06) : .clear),
                    in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .onHover { hovering = $0 }
        .contextMenu { actions }
        .help(job.projectFolder.map { "Hands over to \($0)" } ?? "No project folder chosen yet")
    }

    /// These act on the open job, so the job is opened first.
    @ViewBuilder private var actions: some View {
        Button("Rename…", systemImage: "pencil") { model.openJob(job.id); model.renameJob() }
        Button(job.projectFolder == nil ? "Choose project folder…" : "Change project folder…", systemImage: "folder") {
            model.openJob(job.id)
            _ = model.chooseProject()
        }
        Button(job.localAddress == nil ? "Set local address…" : "Change local address…", systemImage: "network") {
            model.openJob(job.id)
            model.changeLocalAddress()
        }
        Button(job.houseRules == nil ? "Add house rules…" : "House rules…", systemImage: "ruler") {
            model.openJob(job.id)
            model.editHouseRules()
        }
        Divider()
        Button("Delete job…", systemImage: "trash", role: .destructive) { model.openJob(job.id); model.deleteJob() }
            .disabled(job.isBlank)
    }
}

struct RoomRow: View {
    var room: Room
    var selected: Bool
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        HStack(spacing: 10) {
            Thumbnail(path: room.imagePath)
                .frame(width: 44, height: 44)
                .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 5, style: .continuous).strokeBorder(Theme.tileStroke(contrast, normal: 0.25), lineWidth: 1))
            VStack(alignment: .leading, spacing: 2) {
                // What the screen is, once he's said; the file's name until then.
                Text(room.screen ?? room.label)
                    .font(Theme.body(12, weight: .medium))
                    .foregroundStyle(Theme.chalk)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                    .help(room.label)
                status
            }
            Spacer(minLength: 0)
        }
        .padding(6)
        .background(selected ? Color.white.opacity(0.12) : .clear, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
    }

    @ViewBuilder private var status: some View {
        Group {
            switch room.state {
            case .waiting:
                Text(room.isHeld ? "Stopped" : "Waiting").foregroundStyle(Theme.dimChalk(contrast))
            case .inspecting:
                Text("Looking…").foregroundStyle(Theme.tape)
            case .failed:
                Text("Not inspected").foregroundStyle(Theme.minor)
            case .done:
                let open = room.openSnags
                if open.isEmpty {
                    Text("Clean").foregroundStyle(Theme.cleanOnBlueprint)
                } else {
                    HStack(spacing: 3) {
                        ForEach(open.prefix(4)) { snag in
                            Circle().fill(Theme.sticker(snag.severity)).frame(width: 7, height: 7)
                        }
                        Text("\(open.count) \(open.count == 1 ? "snag" : "snags")")
                            .foregroundStyle(Theme.dimChalk(contrast))
                            .padding(.leading, 2)
                    }
                }
            }
        }
        .font(Theme.body(11, weight: .medium))
    }
}

/// A small copy of a screenshot for the sidebar. Made off the main thread and shown when it's ready;
/// made at once when drawing to an image, where nothing waits.
struct Thumbnail: View {
    var path: String
    @Environment(\.drawingToImage) private var drawingToImage
    @State private var loaded: NSImage?

    var body: some View {
        let image = loaded ?? ImageCache.cachedThumbnail(at: path) ?? (drawingToImage ? ImageCache.thumbnailNow(at: path) : nil)
        Group {
            if let image {
                Image(nsImage: image).resizable().aspectRatio(contentMode: .fill)
            } else {
                Rectangle().fill(Theme.chalkFill)
            }
        }
        .task(id: path) {
            loaded = nil
            guard !drawingToImage, ImageCache.cachedThumbnail(at: path) == nil else { return }
            loaded = await ImageCache.thumbnail(at: path)
        }
    }
}

enum ImageCache {
    /// The sidebar's thumbnails are 44 points square, filled: their short edge is made this many pixels
    /// (44 at 2x, and a little over), then cropped to the square the sidebar shows.
    static let thumbnailPixels: CGFloat = 96
    /// The most decoded on the way, so a very tall page doesn't make a large one even for a moment.
    static let thumbnailMaxPixels: CGFloat = 2048

    /// Full-size screenshots are large once drawn; only the stage needs them, and only a few.
    private static let full: NSCache<NSString, NSImage> = {
        let cache = NSCache<NSString, NSImage>()
        cache.countLimit = 3
        return cache
    }()

    private final class Small {
        let image: NSImage
        let modified: Date?
        init(image: NSImage, modified: Date?) { self.image = image; self.modified = modified }
    }

    private static let small: NSCache<NSString, Small> = {
        let cache = NSCache<NSString, Small>()
        cache.countLimit = 600
        return cache
    }()

    /// The screenshot at full size, for the stage.
    static func stageImage(at path: String) -> NSImage? {
        if let hit = full.object(forKey: path as NSString) { return hit }
        guard let image = NSImage(contentsOfFile: path) else { return nil }
        full.setObject(image, forKey: path as NSString)
        return image
    }

    private static func modified(_ path: String) -> Date? {
        (try? FileManager.default.attributesOfItem(atPath: path))?[.modificationDate] as? Date
    }

    /// A thumbnail already made from the file as it is now.
    static func cachedThumbnail(at path: String) -> NSImage? {
        guard let hit = small.object(forKey: path as NSString), hit.modified == modified(path) else { return nil }
        return hit.image
    }

    /// Made on the spot, for drawing to an image.
    static func thumbnailNow(at path: String) -> NSImage? {
        let date = modified(path)
        guard let cg = makeThumbnail(path) else { return nil }
        return keep(cg, path: path, modified: date)
    }

    /// Made off the main thread.
    @MainActor static func thumbnail(at path: String) async -> NSImage? {
        let date = modified(path)
        let made = await Task.detached(priority: .utility) { Box(image: makeThumbnail(path)) }.value
        guard !Task.isCancelled, let cg = made.image else { return nil }
        return keep(cg, path: path, modified: date)
    }

    private struct Box: @unchecked Sendable { let image: CGImage? }

    private static func keep(_ cg: CGImage, path: String, modified: Date?) -> NSImage {
        let image = NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
        small.setObject(Small(image: image, modified: modified), forKey: path as NSString)
        return image
    }

    /// Decodes only as many pixels as the thumbnail needs, never the whole screenshot.
    nonisolated private static func makeThumbnail(_ path: String) -> CGImage? {
        let url = URL(fileURLWithPath: path) as CFURL
        guard let source = CGImageSourceCreateWithURL(url, [kCGImageSourceShouldCache: false] as CFDictionary) else { return nil }
        var longest = thumbnailPixels
        if let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
           let width = properties[kCGImagePropertyPixelWidth] as? CGFloat,
           let height = properties[kCGImagePropertyPixelHeight] as? CGFloat,
           min(width, height) > 0 {
            longest = min(thumbnailPixels * max(width, height) / min(width, height), thumbnailMaxPixels)
        }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: Int(longest.rounded()),
        ]
        guard let made = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        // Only the middle square shows, as the sidebar fills its square with it.
        let side = min(made.width, made.height)
        let square = CGRect(x: (made.width - side) / 2, y: (made.height - side) / 2, width: side, height: side)
        // Drawn into a bitmap of its own: a cropped image would keep the whole decoded one alive.
        guard let cropped = made.cropping(to: square),
              let context = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return made }
        context.draw(cropped, in: CGRect(x: 0, y: 0, width: side, height: side))
        return context.makeImage() ?? made
    }

    /// The file may have been replaced; read it again next time.
    static func forget(_ path: String) {
        full.removeObject(forKey: path as NSString)
        small.removeObject(forKey: path as NSString)
    }
}

/// States the offline render shows that the model only reaches in a real launch (a jobs file it may
/// not save over, a first inspection waiting for the go-ahead). Never set in the app.
struct RenderPreview {
    var banner: String?
    var goAhead = false
    /// The snag list's dismissed snags shown, not folded away.
    var dismissedOpen = false
}

private struct RenderPreviewKey: EnvironmentKey {
    static let defaultValue = RenderPreview()
}

extension EnvironmentValues {
    var renderPreview: RenderPreview {
        get { self[RenderPreviewKey.self] }
        set { self[RenderPreviewKey.self] = newValue }
    }
}
