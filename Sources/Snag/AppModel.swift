import AppKit
import SwiftUI
import SnagCore

@MainActor
final class AppModel: ObservableObject {
    /// Every job. The window shows the open one.
    @Published private(set) var book = JobBook() {
        didSet { if book != oldValue { store.save(book) } }
    }
    /// The open job's screens and snag list.
    var round: WalkRound {
        get { book.open.round }
        set { book.open.round = newValue }
    }
    var job: Job { book.open }
    @Published var selectedRoom: Room.ID?
    @Published var selectedSnag: Snag.ID?
    @Published var says = SnailLines.welcome
    /// Something went wrong. Shown in place of what he says until the next action or until dismissed.
    @Published var problem: String?
    /// A plain note about what just happened (files left out, screenshots gone since last time).
    @Published var notice: String?
    /// Screens being looked at a second time.
    @Published var rechecking: Set<Room.ID> = []

    /// Kept with the walk-round, so it survives a relaunch, and dropped as soon as anything reopens.
    var signedOff: Bool { round.isSignedOff }

    let watcher = Watcher()
    private var perch: PerchPanel?
    /// The watcher numbers its screens from 0; this is the room each one became.
    private var watchedRooms: [Room.ID] = []
    /// The screen that's on the watched window right now.
    private var currentWatched: Room.ID?

    let notSnags: NotSnagStore
    let taste: TasteStore
    /// Every decision the owner makes about a snag, kept to mark the inspector against later.
    let rulings: RulingStore
    private let store: JobStore
    /// The job the watched window's screens go on, even if the owner opens another meanwhile.
    private var watchJob: Job.ID?
    private var inspection: Task<Void, Never>?
    /// Bumped by Start over, so a run that's winding down can't touch the new walk-round.
    private var inspectionRun = 0
    private var recheckTasks: [Room.ID: Task<Void, Never>] = [:]
    /// How many screenshots Claude looks at at once.
    private let width = 3
    /// The longest one Claude Code call may take before he gives up on it.
    nonisolated static let callTimeLimit: Double = 180

    init(notSnags: NotSnagStore = NotSnagStore(), store: JobStore = JobStore(),
         taste: TasteStore = TasteStore(), restore: Bool = true) {
        self.notSnags = notSnags
        self.store = store
        self.taste = taste
        // The inbox sits beside the jobs it is about, so a test launch never reads the owner's.
        self.rulings = RulingStore(folder: store.file.deletingLastPathComponent().appendingPathComponent("rulings", isDirectory: true))
        self.inbox = ClaimInbox(folder: store.file.deletingLastPathComponent().appendingPathComponent("inbox", isDirectory: true))
        self.requests = RequestBox(folder: store.file.deletingLastPathComponent().appendingPathComponent("requests", isDirectory: true))
        if restore {
            let saved = store.restore()
            book = saved.book
            if !round.rooms.isEmpty {
                selectedRoom = round.rooms.first?.id
                says = SnailLines.pickedUp(open: round.openCount)
            }
            notice = Self.restoreNotice(saved)
            // `didSet` doesn't run in init: save the trimmed jobs now, or the same screenshots are
            // reported gone at every launch.
            if !saved.missing.isEmpty { store.save(book) }
        }
        // Someone who has had screens inspected already knows what it costs.
        if restore, !Preferences.costAgreed, book.jobs.contains(where: { $0.round.rooms.contains { $0.state == .done && !SampleScreen.isSample($0) } }) {
            Preferences.costAgreed = true
        }
        refreshSetup()
        if restore {
            keepEarlierRulings()
            watchInbox()
            watchRequests()
        }
        // Closing the window while he's watching leaves him on his perch; otherwise it quits Snag.
        if restore {
            AppDelegate.isWatching = { [weak self] in self?.watcher.window != nil }
            // An update waits for an inspection that's running: each one is a paid call.
            Updater.isBusy = { [weak self] in
                guard let self else { return false }
                return !self.rechecking.isEmpty || self.book.jobs.contains { $0.round.rooms.contains { $0.state == .inspecting } }
            }
        }
        checkSetup()
        NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            // Back from installing or signing in in Terminal: look again, and put the card away if it worked.
            Task { @MainActor in if let self, self.setup != .ready { self.checkSetup() } }
        }
        // For driving the app in a test launch: `SNAG_WATCH_WINDOW=<window id>` starts watching it.
        if restore, let wanted = ProcessInfo.processInfo.environment["SNAG_WATCH_WINDOW"].flatMap(UInt32.init) {
            Task { [weak self] in
                try? await Task.sleep(for: .seconds(1))
                if let entry = WindowList.current().first(where: { $0.id == wanted }) { self?.startWatching(entry) }
            }
        }
        // For driving the app in a test launch: `SNAG_ADD_SCREENS=<path>:<path>` adds those screenshots
        // a moment after launch, as if they'd been dropped on the window.
        if restore, let paths = ProcessInfo.processInfo.environment["SNAG_ADD_SCREENS"], !paths.isEmpty {
            Task { [weak self] in
                try? await Task.sleep(for: .seconds(2))
                self?.addPicked(paths.split(separator: ":").map { URL(fileURLWithPath: String($0)) })
            }
        }
        // A first visit: he shows what he does on a screen of his own before asking for anything.
        if restore, book.jobs.allSatisfy(\.round.rooms.isEmpty), !Preferences.welcomed {
            Preferences.welcomed = true
            showSample()
        }
        watcher.onNewScreen = { [weak self] url in self?.watcherSaw(url) }
        watcher.onRevisit = { [weak self] index in self?.watcherReturned(to: index) }
        watcher.takenNames = { [weak self] in Set(self?.round.rooms.map(\.label) ?? []) }
        watcher.onStop = { [weak self] reason in
            self?.currentWatched = nil
            self?.watchJob = nil
            self?.says = reason ?? SnailLines.stoppedWatching
        }
    }

    private static func restoreNotice(_ saved: JobStore.Restored) -> String? {
        if saved.keptAside != nil {
            return "Last time's jobs couldn't be read, so this is a fresh start. The old file is kept in Snag's folder in Application Support."
        }
        if saved.sortedFromOneList {
            let names = saved.book.jobs.map(\.displayName).joined(separator: ", ")
            return "Your screens are sorted into jobs now, one per app: \(names). Switch between them from the job's name up here."
        }
        switch saved.missing.count {
        case 0: return nil
        case 1: return "\(URL(fileURLWithPath: saved.missing[0]).lastPathComponent) has gone since last time, so it's off its job."
        default: return "\(saved.missing.count) screenshots have gone since last time, so they're off their jobs."
        }
    }

    var room: Room? {
        round.rooms.first { $0.id == selectedRoom }
    }

    /// The message in the speech bubble is out of date once the owner does something else.
    private func clearMessages() {
        problem = nil
        notice = nil
    }

    func dismissMessage() {
        clearMessages()
    }

    // MARK: Adding screens

    /// Screens from the watcher, the web capture and the simulators: added as they are.
    @discardableResult
    func add(_ urls: [URL]) -> [Room.ID] {
        apply(round.plan(adding: ImageFiles.gather(from: urls)))
    }

    /// Files and folders the owner chose or dropped. Folders are searched off the main thread; anything
    /// left out (not a screenshot, already here, over the limit for one go) is said plainly.
    func addPicked(_ urls: [URL]) {
        guard !urls.isEmpty else { return }
        clearMessages()
        Task {
            let intake = await Task.detached { ImageFiles.gather(from: urls) }.value
            let plan = round.plan(adding: intake, limit: Preferences.screenLimit)
            apply(plan)
            notice = plan.message
        }
    }

    /// Screenshots from a web capture, onto the job for that site: held to the same limit for one go as chosen files, since one
    /// press with the sitemap on can take hundreds. Returns the plain note on what was held back, if any.
    @discardableResult
    func addWebCaptures(_ urls: [URL], site: String, origins: [String: WebOrigin] = [:]) -> String? {
        clearMessages()
        if !urls.isEmpty {
            let before = book.openID
            putSampleAway()
            showJob(book.open(source: JobSource.site(site), name: site), from: before)
        }
        let plan = round.plan(adding: ImageFiles.gather(from: urls), limit: Preferences.screenLimit)
        apply(plan)
        // Each new screen remembers the page, size and place it was taken at, for a look again.
        for index in round.rooms.indices where round.rooms[index].web == nil {
            if let origin = origins[URL(fileURLWithPath: round.rooms[index].imagePath).standardizedFileURL.path] {
                round.rooms[index].web = origin
            }
        }
        let folder = urls.first?.deletingLastPathComponent()
        let next = folder.map { _ in "The rest are saved beside them (right-click one › Show in Finder): add that folder for the next \(min(plan.limit ?? 0, plan.overLimit))." }
        notice = plan.message(next: next)
        return notice
    }

    @discardableResult
    private func apply(_ plan: AddPlan) -> [Room.ID] {
        guard !plan.paths.isEmpty else { return [] }
        // The owner's own screens have arrived: his sample has done its job.
        putSampleAway()
        let rooms = plan.paths.map { Room(imagePath: $0) }
        round.rooms += rooms
        round.signedOffAt = nil
        if selectedRoom == nil { selectedRoom = round.rooms.first?.id }
        inspect()
        return rooms.map(\.id)
    }

    // MARK: Is Claude Code ready

    /// What stands between the owner and an inspection. A card under the header says what to do.
    @Published private(set) var setup: FirstRun.Setup = .ready
    /// Screens are waiting for the owner to see what an inspection costs and say go.
    @Published private(set) var awaitingGoAhead = false
    /// True once Claude Code has said it isn't signed in, until it says otherwise.
    private(set) var signedOut = false
    /// A problem that arrived while he was showing his sample; said once he's finished.
    private var heldProblem: String?

    private func refreshSetup() {
        let now = FirstRun.setup(claudeFound: ClaudeCLI.locate() != nil, signedOut: signedOut)
        guard now != setup else { return }
        let before = setup
        setup = now
        if now == .ready {
            if before == .signedOut { says = SnailLines.signedIn } else { says = SnailLines.claudeFound }
            // Screens that were added while he couldn't look.
            inspect()
        }
    }

    /// Look for Claude Code and ask whether it's signed in (free, no inspection). `asked` is the
    /// owner pressing Check again, who is owed an answer either way.
    func checkSetup(asked: Bool = false) {
        Task {
            if ClaudeCLI.locate() == nil { await ClaudeCLI.searchShell() }
            if ClaudeCLI.locate() != nil {
                switch await ClaudeCLI.signInStatus() {
                case .signedOut: signedOut = true
                case .signedIn: signedOut = false
                case .unknown: break
                }
            }
            refreshSetup()
            guard asked else { return }
            switch setup {
            case .ready: says = SnailLines.signedIn
            case .noClaudeCode: says = SnailLines.stillNoClaude
            case .signedOut: says = SnailLines.stillSignedOut
            }
        }
    }

    /// Why screens that are waiting aren't being looked at, when it isn't simply their turn.
    var heldUp: (title: String, detail: String, caption: String)? {
        switch setup {
        case .noClaudeCode: return ("Waiting for Claude Code", "He'll start as soon as it's installed and signed in.", "WAITING FOR CLAUDE CODE")
        case .signedOut: return ("Waiting for you to sign in", "He'll start as soon as Claude Code is signed in.", "WAITING FOR CLAUDE CODE TO BE SIGNED IN")
        case .ready: return awaitingGoAhead ? ("Waiting for your go-ahead", "Nothing is sent until you say so, up at the top.", "WAITING FOR YOUR GO-AHEAD") : nil
        }
    }

    /// How many screens are waiting for the go-ahead, across every job.
    var waitingForGoAhead: Int {
        book.jobs.reduce(0) { $0 + $1.round.rooms.filter { $0.state == .waiting }.count }
    }

    /// The owner has read what an inspection costs and said go. Asked once.
    func agreeToCost() {
        Preferences.costAgreed = true
        awaitingGoAhead = false
        inspect()
    }

    func copyInstallCommand() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(FirstRun.installCommand, forType: .string)
        says = SnailLines.installCopied
    }

    func openInstallGuide() {
        if let url = URL(string: FirstRun.installGuide) { NSWorkspace.shared.open(url) }
    }

    /// Opens Terminal on Claude Code's own sign-in.
    func signInInTerminal() {
        guard let claude = ClaudeCLI.locate() else { return checkSetup(asked: true) }
        let script = store.file.deletingLastPathComponent().appendingPathComponent("Sign in to Claude Code.command")
        do {
            try FileManager.default.createDirectory(at: script.deletingLastPathComponent(), withIntermediateDirectories: true)
            try FirstRun.signInScript(claude: claude).write(to: script, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
            guard NSWorkspace.shared.open(script) else { throw CocoaError(.fileNoSuchFile) }
            says = SnailLines.signingIn
        } catch {
            problem = "Couldn't open Terminal. Open it yourself and run: claude auth login"
        }
    }

    /// Quit and open again: macOS only lets a newly allowed app record the screen once it's reopened.
    func reopenSnag() {
        let bundle = Bundle.main.bundlePath
        guard bundle.hasSuffix(".app") else { return }
        let open = Process()
        open.executableURL = URL(fileURLWithPath: "/bin/sh")
        // Waits for this copy to go, then opens it afresh.
        open.arguments = ["-c", "while kill -0 \(ProcessInfo.processInfo.processIdentifier) 2>/dev/null; do sleep 0.2; done; /usr/bin/open \"$0\"", bundle]
        open.environment = [:]
        guard (try? open.run()) != nil else { return }
        NSApp.terminate(nil)
    }

    // MARK: The sample screen

    @Published private(set) var sampleIsPlaying = false

    private var sampleShow: Task<Void, Never>?

    var isShowingSample: Bool { round.rooms.contains(where: SampleScreen.isSample) }

    /// Put his sample screen on the walk-round and let the owner watch him snag it. Nothing is sent to
    /// Claude Code: the screen and its faults are his own.
    func showSample() {
        sampleShow?.cancel()
        putSampleAway()
        guard let path = try? SampleScreen.write() else { return }
        ImageCache.forget(path)
        let room = Room(imagePath: path, screen: SampleScreen.screen, state: .inspecting)
        round.rooms.insert(room, at: 0)
        selectedRoom = room.id
        selectedSnag = nil
        heldProblem = problem ?? heldProblem
        sampleIsPlaying = true
        problem = nil
        notice = nil
        says = SnailLines.sampleStart
        sampleShow = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1.4))
            for snag in SampleScreen.snags {
                guard !Task.isCancelled, let self, let index = self.round.rooms.firstIndex(where: { $0.id == room.id }) else { return }
                withAnimation(.spring(response: 0.34, dampingFraction: 0.55)) {
                    self.round.rooms[index].snags.append(snag)
                    self.selectedSnag = snag.id
                }
                try? await Task.sleep(for: .seconds(0.9))
            }
            guard !Task.isCancelled, let self, let index = self.round.rooms.firstIndex(where: { $0.id == room.id }) else { return }
            self.round.rooms[index].state = .done
            self.selectedSnag = nil
            self.says = SnailLines.sampleDone
            // Held back so it didn't talk over him.
            self.sampleIsPlaying = false
            if let held = self.heldProblem { self.problem = held; self.heldProblem = nil }
        }
    }

    private func putSampleAway() {
        sampleShow?.cancel()
        for room in round.rooms where SampleScreen.isSample(room) { ImageCache.forget(room.imagePath) }
        round.rooms.removeAll(where: SampleScreen.isSample)
        if let selectedRoom, !round.rooms.contains(where: { $0.id == selectedRoom }) {
            self.selectedRoom = round.rooms.first?.id
            selectedSnag = nil
        }
    }

    /// The walk-round without his sample: what's really the owner's to copy or hand over.
    private var ownRound: WalkRound {
        var own = round
        own.rooms.removeAll(where: SampleScreen.isSample)
        return own
    }

    func choose() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        panel.allowedContentTypes = [.image, .folder]
        panel.prompt = "Show him round"
        if panel.runModal() == .OK { addPicked(panel.urls) }
    }

    func captureSimulators() {
        clearMessages()
        Task {
            do {
                let shots = try await Task.detached { try SimulatorCapture.captureBooted() }.value
                add(shots)
            } catch {
                problem = error.localizedDescription
            }
        }
    }

    func remove(_ id: Room.ID) {
        recheckTasks[id]?.cancel()
        if let path = round.rooms.first(where: { $0.id == id })?.imagePath { ImageCache.forget(path) }
        round.rooms.removeAll { $0.id == id }
        if selectedRoom == id {
            selectedRoom = round.rooms.first?.id
            selectedSnag = nil
        }
        if round.rooms.isEmpty {
            says = SnailLines.welcome
            clearMessages()
        }
    }

    func startOver() {
        inspection?.cancel()
        inspection = nil
        inspectionRun += 1
        recheckTasks.values.forEach { $0.cancel() }
        recheckTasks = [:]
        rechecking = []
        watcher.stop()
        watchedRooms = []
        round = WalkRound()
        // Screens he was part-way through on other jobs go back in the queue.
        book.requeueInspecting()
        inspect()
        selectedRoom = nil
        selectedSnag = nil
        notice = nil
        problem = nil
        awaitingGoAhead = false
        says = SnailLines.welcome
    }

    // MARK: Inspecting

    func inspect() {
        guard inspection == nil, book.hasWaiting else {
            if !book.hasWaiting { awaitingGoAhead = false }
            return
        }
        // Without Claude Code, or signed out, the screens wait and the card says what to do.
        guard setup == .ready else { return }
        // The first inspection the owner pays for waits until they've seen what one costs.
        guard Preferences.costAgreed else {
            if !awaitingGoAhead { says = SnailLines.beforeILook }
            awaitingGoAhead = true
            return
        }
        problem = nil
        inspectionRun += 1
        let run = inspectionRun
        inspection = Task { [weak self] in
            await self?.runInspection()
            guard let self, self.inspectionRun == run else { return }
            self.inspection = nil
            // Screens added or retried while the last ones were finishing.
            self.inspect()
        }
    }

    private func runInspection() async {
        await withTaskGroup(of: (Room.ID, Result<ClaudeCLI.Reply, Error>).self) { group in
            var running = 0
            while running < width, let next = claimNextWaiting() {
                let rubric = currentRubric(job: next.jobID), model = Preferences.model
                group.addTask { await Self.look(at: next, rubric: rubric, model: model) }
                running += 1
            }
            updateLine()
            for await (id, result) in group {
                running -= 1
                if Task.isCancelled { group.cancelAll(); break }
                // The screen may be on a job that isn't open any more: the answer still goes to it.
                switch result {
                case .success(let reply): book.updateRoom(id) { $0.take(reply) }
                case .failure(let error):
                    let failure = CallProblem(error) ?? CallProblem(message: WalkRoundStore.interrupted, stopsTheRest: false)
                    if book.updateRoom(id, { $0.state = .failed(failure.message) }) { problem = failure.message }
                    if failure.stopsTheRest { book.failWaiting(failure.message) }
                }
                reflectWatched()
                while running < width, let next = claimNextWaiting() {
                    let rubric = currentRubric(job: next.jobID), model = Preferences.model
                    group.addTask { await Self.look(at: next, rubric: rubric, model: model) }
                    running += 1
                }
                updateLine()
            }
        }
        updateLine()
    }

    /// Read afresh for every screen, so a change in Settings counts from the next screen he starts on.
    /// He is reminded only of what was dismissed on the job the screen is on.
    private func currentRubric(job: Job.ID) -> Rubric {
        Rubric(taste: taste.load(), notSnags: notSnags.lines(forJob: job), houseRules: book.job(job)?.houseRules ?? "")
    }

    /// The next screen nobody has started on, on any job, marked as being looked at.
    private func claimNextWaiting() -> (id: Room.ID, path: String, job: String, jobID: Job.ID)? {
        book.claimNextWaiting()
    }

    private nonisolated static func look(at room: (id: Room.ID, path: String, job: String, jobID: Job.ID), rubric: Rubric, model: String?) async -> (Room.ID, Result<ClaudeCLI.Reply, Error>) {
        do {
            let reply = try await ImageFiles.withReadableCopy(of: room.path) { path in
                try await TimeLimit.run(seconds: callTimeLimit) {
                    try await ClaudeCLI.inspect(imagePath: path, rubric: rubric, model: model, job: room.job)
                }
            }
            return (room.id, .success(reply))
        } catch {
            return (room.id, .failure(error))
        }
    }

    func retry(_ id: Room.ID) {
        clearMessages()
        reset(id)
        inspect()
    }

    /// Every screen that couldn't be inspected, again.
    func retryFailed() {
        clearMessages()
        for room in round.rooms where room.hasFailed { reset(room.id) }
        inspect()
    }

    private func reset(_ id: Room.ID) {
        guard let index = round.rooms.firstIndex(where: { $0.id == id }),
              round.rooms[index].state != .inspecting, !rechecking.contains(id) else { return }
        round.rooms[index].state = .waiting
        round.rooms[index].snags = []
        round.signedOffAt = nil
    }

    private func updateLine() {
        let total = round.rooms.count
        if round.isInspecting {
            says = SnailLines.inspecting(done: round.inspectedCount, of: total)
        } else if total > 0 {
            says = SnailLines.found(round.openCount, rooms: round.rooms.filter { !$0.openSnags.isEmpty }.count)
        }
    }

    // MARK: Watching a window

    func startWatching(_ entry: WindowList.Entry) {
        // Which job these screens are for: the app's own, or for a browser or the Simulator, ask.
        let before = book.openID
        putSampleAway()
        if JobSource.needsAsking(app: entry.app) {
            guard let name = askWhichJob(for: entry) else { return }
            showJob(book.open(named: name), from: before)
        } else {
            showJob(book.open(source: JobSource.app(entry.app), name: entry.app), from: before)
        }
        watchJob = book.openID
        problem = nil
        watchedRooms = []
        currentWatched = nil
        watcher.screenLimit = Preferences.screenLimit
        watcher.automatic = Preferences.watchAutomatically
        if perch == nil {
            let panel = PerchPanel(watcher: watcher)
            // Normally a click on him means "inspect this screen". When he's inspecting every screen
            // by himself, a click opens Snag instead.
            panel.onClick = { [weak self] in
                guard let self else { return }
                if self.watcher.automatic { self.comeForward() } else { self.watcher.snap() }
            }
            panel.onOpenSnag = { [weak self] in self?.comeForward() }
            perch = panel
        }
        watcher.onSnapFailed = { [weak self] why in self?.problem = why }
        watcher.start(window: entry)
        says = SnailLines.watching(entry.app, automatic: watcher.automatic)
    }

    func stopWatching() {
        watcher.stop()
    }

    private func watcherSaw(_ url: URL) {
        // The owner may have opened another job since: this screen still belongs to the watched one.
        if let watchJob, watchJob != book.openID { openJob(watchJob) }
        guard let id = add([url]).first else { return }
        watchedRooms.append(id)
        currentWatched = id
        selectedRoom = id
        selectedSnag = nil
        watcher.markLooking()
    }

    private func watcherReturned(to index: Int) {
        guard watchedRooms.indices.contains(index) else { return }
        currentWatched = watchedRooms[index]
        if round.rooms.contains(where: { $0.id == currentWatched }) {
            selectedRoom = currentWatched
            selectedSnag = nil
        }
        reflectWatched()
    }

    /// Show on the perch how the screen that's up right now came out.
    private func reflectWatched() {
        guard watcher.window != nil, let room = round.rooms.first(where: { $0.id == currentWatched }) else { return }
        switch room.state {
        case .waiting, .inspecting: watcher.markLooking()
        case .done: watcher.markResult(open: room.openSnags.count, major: room.openSnags.contains { $0.severity == .major })
        case .failed: break
        }
    }

    /// Opens the main window again after it has been closed. Set by the window itself.
    var reopenWindow: (() -> Void)?

    private func comeForward() {
        NSApp.activate(ignoringOtherApps: true)
        if let window = NSApp.windows.first(where: { $0.canBecomeMain && $0.isVisible }) {
            window.makeKeyAndOrderFront(nil)
        } else {
            // The owner closed the window and left him watching: open it again, and if the scene
            // kept the old one hidden instead, show that.
            reopenWindow?()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                if !NSApp.windows.contains(where: { $0.canBecomeMain && $0.isVisible }) {
                    NSApp.windows.first { $0.canBecomeMain }?.makeKeyAndOrderFront(nil)
                }
            }
        }
        if let currentWatched, round.rooms.contains(where: { $0.id == currentWatched }) {
            selectedRoom = currentWatched
        }
    }

    /// The first time rulings are kept: take in what was already decided on the screens still here, so
    /// the scorecard doesn't start from nothing. Who ticked a snag off wasn't recorded then.
    private func keepEarlierRulings() {
        guard !FileManager.default.fileExists(atPath: rulings.file.path) else { return }
        for job in book.jobs {
            for room in job.round.rooms where !SampleScreen.isSample(room) {
                for snag in room.snags where snag.status != .open {
                    try? rulings.record(snag, on: room, job: job.displayName, verdict: snag.status == .fixed ? .real : .notASnag, by: .owner)
                }
            }
        }
    }

    /// The owner saw a fault on the selected screen that he didn't raise. Kept for the scorecard, where
    /// it is the only kind of case that can show a change finding more.
    func reportMissed() {
        clearMessages()
        guard let room, !SampleScreen.isSample(room) else { return }
        guard let words = Self.askForText(title: "What did he miss?",
                                          detail: "Say what's wrong and where, as you'd tell someone. It's kept to mark him against later; it isn't added to this list.",
                                          value: "", button: "Keep"),
              !words.trimmingCharacters(in: .whitespaces).isEmpty else { return }
        do {
            try rulings.recordMissed(words, on: room, job: job.displayName)
            says = SnailLines.missedNoted
        } catch {
            problem = "Couldn't keep that: \(error.localizedDescription)"
        }
    }

    // MARK: What an agent says it fixed

    private let inbox: ClaimInbox
    private var inboxSource: DispatchSourceFileSystemObject?

    /// Take in whatever agents have reported through `Snag --mcp`, now and whenever more arrives.
    private func watchInbox() {
        try? FileManager.default.createDirectory(at: inbox.folder, withIntermediateDirectories: true)
        takeClaims()
        let descriptor = open(inbox.folder.path, O_EVTONLY)
        guard descriptor >= 0 else { return }
        let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: descriptor, eventMask: .write, queue: .main)
        source.setEventHandler { [weak self] in
            MainActor.assumeIsolated { self?.takeClaims() }
        }
        source.setCancelHandler { close(descriptor) }
        source.resume()
        inboxSource = source
    }

    private func takeClaims() {
        var fixed = 0, queried = 0
        for claim in inbox.drain() {
            let noted = book.take(claim)
            if claim.kind == .query { queried += noted } else { fixed += noted }
        }
        guard fixed + queried > 0 else { return }
        says = SnailLines.agentSaid(fixed: fixed, queried: queried)
    }

    // MARK: What an agent asks him to do

    private let requests: RequestBox
    private var requestSource: DispatchSourceFileSystemObject?
    private var agentQueue: [AgentRequest] = []
    private var agentWork: Task<Void, Never>?

    /// Take in requests left by `Snag --mcp` (inspect this page, look again at that job), now and
    /// whenever more arrive. One at a time: each drives the same capture window.
    private func watchRequests() {
        try? FileManager.default.createDirectory(at: requests.folder, withIntermediateDirectories: true)
        requests.sweep()
        takeRequests()
        let descriptor = open(requests.folder.path, O_EVTONLY)
        guard descriptor >= 0 else { return }
        let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: descriptor, eventMask: .write, queue: .main)
        source.setEventHandler { [weak self] in
            MainActor.assumeIsolated { self?.takeRequests() }
        }
        source.setCancelHandler { close(descriptor) }
        source.resume()
        requestSource = source
    }

    private func takeRequests() {
        let new = requests.drain()
        guard !new.isEmpty else { return }
        for request in new { requests.report(AgentStatus(.working, "Snag has it and will start shortly."), for: request.id) }
        agentQueue += new
        guard agentWork == nil else { return }
        agentWork = Task { [weak self] in
            while let next = self?.nextAgentRequest() {
                guard let self else { return }
                let status = await self.serve(next)
                self.requests.report(status, for: next.id)
            }
            self?.agentWork = nil
        }
    }

    private func nextAgentRequest() -> AgentRequest? {
        agentQueue.isEmpty ? nil : agentQueue.removeFirst()
    }

    private func serve(_ request: AgentRequest) async -> AgentStatus {
        if let refusal = FirstRun.agentRefusal(setup: setup, costAgreed: Preferences.costAgreed) {
            return AgentStatus(.failed, refusal)
        }
        guard Preferences.agentsMayInspect else {
            return AgentStatus(.failed, "The owner has turned off inspections at an agent's request (Snag › Settings › Agents). Work from get_snags, and leave checking to the owner.")
        }
        switch request.kind {
        case .inspect: return await serveInspect(request)
        case .lookAgain: return request.screen == nil ? await serveLookAgain(request) : await serveLookAgainAtSimulator(request)
        case .simulator: return await serveSimulator(request)
        }
    }

    /// How many more screens an agent may have inspected on this job before the owner is asked.
    private func agentScreensLeft(on id: Job.ID) -> Int {
        max(0, Preferences.agentScreenLimit - (book.job(id)?.agentScreens ?? 0))
    }

    /// True when an agent has used up what the owner allows on the open job.
    var agentAtLimit: Bool { job.agentScreens >= Preferences.agentScreenLimit }

    func allowAgentMore() {
        book.allowAgentScreens(for: book.openID)
        says = SnailLines.agentAllowed(Preferences.agentScreenLimit)
    }

    private func serveInspect(_ request: AgentRequest) async -> AgentStatus {
        guard let url = request.url.flatMap(WebShot.address(from:)) else {
            return AgentStatus(.failed, request.url.flatMap(WebShot.addressProblem) ?? "That isn't a web address.")
        }
        let jobID: Job.ID
        switch AgentWork.target(url: url, named: request.job, in: book) {
        case .failure(let refusal): return AgentStatus(.failed, refusal.message)
        case .success(.job(let id)): jobID = id
        case .success(.new(let name, let source)): jobID = book.ensureJob(source: source, name: name)
        }
        guard let job = book.job(jobID) else { return AgentStatus(.failed, "That job has gone.") }
        let left = agentScreensLeft(on: jobID)
        guard left > 0 else { return AgentStatus(.failed, AgentWork.overLimit(Preferences.agentScreenLimit, job: job.displayName)) }
        // An agent working on the site knows where it runs: keep it for the look agains to come.
        let host = url.port.map { "\(url.host ?? ""):\($0)" } ?? (url.host ?? "the page")
        if AgentWork.isLocal(url), job.localAddress == nil { book.setLocalAddress("\(url.scheme ?? "http")://\(host)", for: jobID) }

        let sizes = AgentWork.sizes(request.sizes)
        let earlier = job.round.rooms.filter { room in
            room.webOrigin.map { AgentWork.samePage($0, as: url) && sizes.contains($0.size) } ?? false
        }
        if earlier.contains(where: { $0.state == .waiting || $0.state == .inspecting }) {
            return AgentStatus(.failed, "He is inspecting that page already. Use get_snags when he has finished.")
        }
        let open = earlier.reduce(0) { $0 + $1.openSnags.count }
        let queried = earlier.reduce(0) { $0 + $1.snags.filter(\.isQueried).count }
        if open > 0, queried == open {
            return AgentStatus(.failed, "That page has \(open) \(open == 1 ? "snag" : "snags") on \"\(job.displayName)\" that an agent queried, waiting for the owner's ruling, and inspecting it afresh would lose \(open == 1 ? "it" : "them"). Only the owner can rule, and it is one press: ask them to open Snag and choose \"Agree with all\" on that job's snag list (or rule on each). Then call inspect_page again.")
        }
        guard open == 0 else {
            return AgentStatus(.failed, "That page already has \(open) open \(open == 1 ? "snag" : "snags") on \"\(job.displayName)\" (get_snags lists them). Inspecting it afresh would lose them. Fix them, mark_fixed, and use look_again to have them checked.")
        }

        says = SnailLines.agentAsked(host)
        requests.report(AgentStatus(.working, "Capturing \(host)."), for: request.id)
        var capture = WebCapture.Request(url: url)
        capture.sizes = sizes
        capture.wholePage = true
        if let look = earlier.first?.webOrigin?.look { capture.appearance = look }
        let outcome: WebCapture.Outcome
        do {
            outcome = try await WebCapture().run(capture)
        } catch {
            return AgentStatus(.failed, "Couldn't capture \(host): \(error.localizedDescription) If it is a dev server, check it is running.")
        }
        var notes = outcome.notes
        var files = outcome.files
        if files.count > left {
            files[left...].forEach { try? FileManager.default.removeItem(at: $0) }
            notes.append("\(files.count - left) more \(files.count - left == 1 ? "screen was" : "screens were") captured than the owner's limit for agents allows, and left out.")
            files = Array(files.prefix(left))
        }
        guard !files.isEmpty else { return AgentStatus(.failed, "Nothing was captured from \(host).") }
        let rooms = files.map { file in
            Room(imagePath: file.path, web: outcome.origins[file.standardizedFileURL.path])
        }
        book.add(rooms, to: jobID, replacing: Set(earlier.map(\.id)))
        book.noteAgentScreens(rooms.count, for: jobID)
        if jobID == book.openID {
            putSampleAway()
            if selectedRoom == nil || earlier.contains(where: { $0.id == selectedRoom }) { selectedRoom = rooms.first?.id }
        }
        inspect()

        let ids = rooms.map(\.id)
        func unfinished() -> Int {
            ids.filter { id in book.room(id).map { $0.state == .waiting || $0.state == .inspecting } ?? false }.count
        }
        var waited = 0.0
        while unfinished() > 0, waited < 900 {
            requests.report(AgentStatus(.working, "Inspected \(ids.count - unfinished()) of \(ids.count) screens."), for: request.id)
            try? await Task.sleep(for: .seconds(0.5))
            waited += 0.5
        }
        let done = ids.compactMap { book.room($0) }
        if agentScreensLeft(on: jobID) == 0 { notes.append("That uses up what the owner allows an agent to have inspected on this job. A look_again will be refused until they allow more in Snag.") }
        return AgentStatus(.done, AgentWork.inspected(done, job: book.job(jobID)?.displayName ?? job.displayName, notes: notes))
    }

    /// Capture what a running simulator is showing and inspect it. The agent drives the app; he looks.
    private func serveSimulator(_ request: AgentRequest) async -> AgentStatus {
        // A new job is only made once there is a screen to put on it.
        let target: AgentWork.Target
        switch AgentWork.simulatorTarget(named: request.job, in: book) {
        case .failure(let refusal): return AgentStatus(.failed, refusal.message)
        case .success(let found): target = found
        }
        if case .job(let id) = target, let job = book.job(id), agentScreensLeft(on: id) == 0 {
            return AgentStatus(.failed, AgentWork.overLimit(Preferences.agentScreenLimit, job: job.displayName))
        }

        let wanted = request.device
        let shots: [(device: SimulatorCapture.Device, file: URL)]
        do {
            shots = try await Task.detached {
                switch AgentWork.devices(wanted, from: (try? SimulatorCapture.booted()) ?? []) {
                case .failure(let refusal): throw refusal
                case .success(let devices): return try SimulatorCapture.capture(devices)
                }
            }.value
        } catch let refusal as AgentWork.Refusal {
            return AgentStatus(.failed, refusal.message)
        } catch {
            return AgentStatus(.failed, error.localizedDescription)
        }
        // The same screen twice is a paid call that tells nobody anything, and two lists for one screen.
        let existing: [Room] = { if case .job(let id) = target { return book.job(id)?.round.rooms ?? [] } else { return [] } }()
        let known = await Task.detached { [rooms = existing] in
            rooms.filter { $0.simulator != nil }.map { (room: $0, print: Fingerprint(file: URL(fileURLWithPath: $0.imagePath))) }
        }.value
        guard let shot = shots.first else { return AgentStatus(.failed, SimulatorCapture.Failure.noScreenshots.localizedDescription) }
        if let repeated = AgentWork.repeated(Fingerprint(file: shot.file), among: known) {
            shots.forEach { try? FileManager.default.removeItem(at: $0.file) }
            return AgentStatus(.failed, AgentWork.alreadyInspected(repeated))
        }

        let jobID: Job.ID
        switch target {
        case .job(let id): jobID = id
        case .new(let name, let source): jobID = book.ensureJob(source: source, name: name)
        }
        guard let job = book.job(jobID) else { return AgentStatus(.failed, "That job has gone.") }
        says = SnailLines.agentAsked(shot.device.name)
        requests.report(AgentStatus(.working, "Captured \(shot.device.name). Inspecting it."), for: request.id)
        let room = Room(imagePath: shot.file.path, simulator: shot.device.name)
        book.add([room], to: jobID)
        book.noteAgentScreens(1, for: jobID)
        if jobID == book.openID {
            putSampleAway()
            selectedRoom = room.id
        }
        inspect()
        var waited = 0.0
        while book.room(room.id).map({ $0.state == .waiting || $0.state == .inspecting }) ?? false, waited < 900 {
            try? await Task.sleep(for: .seconds(0.5))
            waited += 0.5
        }
        var notes: [String] = []
        if agentScreensLeft(on: jobID) == 0 { notes.append("That uses up what the owner allows an agent to have inspected on this job. Another will be refused until they allow more in Snag.") }
        return AgentStatus(.done, AgentWork.inspected(book.room(room.id).map { [$0] } ?? [], job: book.job(jobID)?.displayName ?? job.displayName,
                                                      notes: notes, simulator: true))
    }

    /// Look again at one simulator screen, which the agent says is back up: capture the device afresh
    /// and check the open snags on it. If something else is showing, nothing is decided.
    private func serveLookAgainAtSimulator(_ request: AgentRequest) async -> AgentStatus {
        let job: Job, room: Room
        switch AgentWork.screenToLookAgain(request.screen ?? "", in: book) {
        case .failure(let refusal): return AgentStatus(.failed, refusal.message)
        case .success(let found): (job, room) = found
        }
        guard agentScreensLeft(on: job.id) > 0 else { return AgentStatus(.failed, AgentWork.overLimit(Preferences.agentScreenLimit, job: job.displayName)) }
        guard !rechecking.contains(room.id) else { return AgentStatus(.failed, "He is looking again at that screen already.") }
        let name = room.simulator ?? ""
        let file = URL(fileURLWithPath: Recheck.capturePath(replacing: room.imagePath, stamp: Int(Date().timeIntervalSince1970)))
        do {
            try await Task.detached {
                // The same device, so the screen is the same shape as the one he inspected.
                switch AgentWork.devices(name, from: (try? SimulatorCapture.booted()) ?? []) {
                case .failure(let refusal): throw refusal
                case .success(let devices):
                    guard let device = devices.first, SimulatorCapture.capture(device, to: file) else { throw SimulatorCapture.Failure.noScreenshots }
                }
            }.value
        } catch let refusal as AgentWork.Refusal {
            return AgentStatus(.failed, "That screen was captured from \(name). \(refusal.message)")
        } catch {
            return AgentStatus(.failed, error.localizedDescription)
        }
        requests.report(AgentStatus(.working, "Captured \(name). Looking again."), for: request.id)
        let asked = Set(room.openSnags.map(\.id))
        recheck(room.id, forAgent: true, shot: file)
        await recheckTasks[room.id]?.value
        book.noteAgentScreens(1, for: job.id)
        if let problem { return AgentStatus(.failed, problem) }
        guard let now = book.room(room.id) else { return AgentStatus(.failed, "That screen has gone.") }
        // Nothing changed on it: he judged the simulator to be showing a different screen.
        if now.imagePath == room.imagePath { return AgentStatus(.failed, AgentWork.differentScreen(room)) }
        let gone = now.snags.filter { asked.contains($0.id) && $0.status == .fixed }
        let still = now.openSnags.filter { asked.contains($0.id) }
        return AgentStatus(.done, AgentWork.lookedAgain(job: job.displayName, gone: gone, still: [(now, still)], unchecked: 0, notes: []))
    }

    private func serveLookAgain(_ request: AgentRequest) async -> AgentStatus {
        let job: Job
        switch AgentWork.jobToLookAgain(named: request.job, in: book) {
        case .failure(let refusal): return AgentStatus(.failed, refusal.message)
        case .success(let found): job = found
        }
        if let address = request.address {
            guard WebShot.address(from: address) != nil else {
                return AgentStatus(.failed, WebShot.addressProblem(address) ?? "That isn't a web address.")
            }
            book.setLocalAddress(address, for: job.id)
        }
        let claimed = job.round.rooms.filter { $0.state == .done && $0.snags.contains(where: \.isClaimed) }
        guard !claimed.isEmpty else {
            return AgentStatus(.failed, "Nothing on \"\(job.displayName)\" is reported fixed. Use mark_fixed on what you fixed first, then look_again.")
        }
        let web = claimed.filter { $0.webOrigin != nil }
        var notes: [String] = []
        let simulated = claimed.filter { $0.simulator != nil }
        if !simulated.isEmpty { notes.append(AgentWork.simulatorScreens(simulated)) }
        let others = claimed.count - web.count - simulated.count
        if others > 0 {
            notes.append("\(others) \(others == 1 ? "screen with a reported fix is a screenshot" : "screens with reported fixes are screenshots") the owner gave, which he can't take again himself. The owner looks again at \(others == 1 ? "it" : "those") in Snag.")
        }
        guard !web.isEmpty else {
            return AgentStatus(.failed, notes.joined(separator: " "))
        }
        guard let local = book.job(job.id)?.localAddress, WebShot.address(from: local) != nil else {
            return AgentStatus(.failed, "Say where \"\(job.displayName)\" runs on this Mac: call look_again again with address, for example localhost:3000.")
        }
        let left = agentScreensLeft(on: job.id)
        guard left > 0 else { return AgentStatus(.failed, AgentWork.overLimit(Preferences.agentScreenLimit, job: job.displayName)) }
        let rooms = Array(web.prefix(left))
        if rooms.count < web.count { notes.append("\(web.count - rooms.count) more \(web.count - rooms.count == 1 ? "screen wasn't" : "screens weren't") looked at: the owner's limit for agents on this job is reached.") }

        var asked: [Room.ID: [Snag.ID]] = [:]
        for (index, room) in rooms.enumerated() {
            requests.report(AgentStatus(.working, "Looking again at screen \(index + 1) of \(rooms.count)."), for: request.id)
            asked[room.id] = room.openSnags.map(\.id)
            recheck(room.id, forAgent: true)
            await recheckTasks[room.id]?.value
            book.noteAgentScreens(1, for: job.id)
            // A dev server that's down fails every screen the same way: stop at the first.
            if let problem { return AgentStatus(.failed, problem) }
        }
        var gone: [Snag] = []
        var still: [(room: Room, snags: [Snag])] = []
        var unchecked = 0
        for room in rooms {
            guard let now = book.room(room.id) else { continue }
            let ids = Set(asked[room.id] ?? [])
            gone += now.snags.filter { ids.contains($0.id) && $0.status == .fixed }
            // Still marked as reported: he couldn't match the page to the screen, so nothing was decided.
            unchecked += now.snags.filter { ids.contains($0.id) && $0.isClaimed }.count
            still.append((now, now.openSnags.filter { ids.contains($0.id) && !$0.isClaimed }))
        }
        says = SnailLines.rechecked(fixed: gone.count, left: still.reduce(0) { $0 + $1.snags.count })
        return AgentStatus(.done, AgentWork.lookedAgain(job: job.displayName, gone: gone, still: still, unchecked: unchecked, notes: notes))
    }

    // MARK: Deciding

    func mark(_ snagID: Snag.ID, in roomID: Room.ID, as status: SnagStatus) {
        guard let r = round.rooms.firstIndex(where: { $0.id == roomID }),
              let s = round.rooms[r].snags.firstIndex(where: { $0.id == snagID }) else { return }
        notice = nil
        round.rooms[r].snags[s].status = status
        // Reopened by the owner: whatever an agent said about it no longer stands.
        if status == .open { round.rooms[r].snags[s].claim = nil; round.rooms[r].snags[s].query = nil }
        // Kept for the scorecard. A failure here loses a test case, not the owner's decision, so it stays quiet.
        if !SampleScreen.isSample(round.rooms[r]) {
            let snag = round.rooms[r].snags[s]
            switch status {
            case .fixed: try? rulings.record(snag, on: round.rooms[r], job: job.displayName, verdict: .real, by: .owner)
            case .notASnag: try? rulings.record(snag, on: round.rooms[r], job: job.displayName, verdict: .notASnag, by: .owner)
            case .open: rulings.forget(snagID)
            }
        }
        if status == .notASnag, SampleScreen.isSample(round.rooms[r]) {
            // Trying it out on his sample: don't teach him anything from it.
            says = SnailLines.sampleNoted
        } else if status == .notASnag {
            do {
                try notSnags.add(round.rooms[r].snags[s], jobID: job.id, job: job.displayName)
                says = SnailLines.noted
            } catch {
                problem = "Couldn't save that to the \"not a snag\" list, so he may raise it again: \(error.localizedDescription)"
            }
        }
        if status != .open, selectedSnag == snagID { selectedSnag = nil }
        if status == .open { round.signedOffAt = nil }
        reflectWatched()
    }

    /// Look at a screen again and tick off what's been fixed. If it's the screen on the watched window,
    /// take a new capture of it first; otherwise re-read the same file.
    /// `forAgent`: an agent asked, so the screen may be on a job that isn't open and the owner is
    /// never shown a dialog; the job's local address has to be known already.
    /// `shot`: a capture just taken of the screen as it is now (a simulator's), to check against.
    func recheck(_ roomID: Room.ID, forAgent: Bool = false, shot: URL? = nil) {
        guard let room = book.room(roomID), !rechecking.contains(roomID), room.state == .done else { return }
        let open = room.openSnags
        guard !open.isEmpty else { return }
        clearMessages()
        let screen = room.screen
        let oldPath = room.imagePath
        let liveWindow = (roomID == currentWatched && !forAgent) ? watcher.window : nil
        // A web capture is taken again from where the owner's fix shows: their own machine.
        let origin = liveWindow == nil && shot == nil ? room.webOrigin : nil
        var webAddress: URL?
        if let origin {
            let local = forAgent ? book.jobID(forRoom: roomID).flatMap { book.job($0)?.localAddress } : localAddress(asking: true)
            guard let local, let address = origin.address(onLocal: local) else { return }
            webAddress = address
        }
        if liveWindow == nil, origin == nil, shot == nil, !FileManager.default.fileExists(atPath: oldPath) {
            problem = "The screenshot for this screen isn't there any more, so he can't look again. Add a new screenshot of it."
            return
        }
        rechecking.insert(roomID)
        says = SnailLines.lookingAgain
        let model = Preferences.model
        let jobName = book.jobName(forRoom: roomID)
        recheckTasks[roomID] = Task {
            var fresh: URL? = shot
            defer {
                rechecking.remove(roomID)
                recheckTasks[roomID] = nil
            }
            do {
                var path = shot?.path ?? oldPath
                if shot != nil {
                    // Captured already, by whoever asked.
                } else if let liveWindow {
                    let image = try await WindowCapture.capture(windowID: liveWindow.id)
                    try Task.checkCancellation()
                    let file = URL(fileURLWithPath: Recheck.capturePath(replacing: oldPath, stamp: Int(Date().timeIntervalSince1970)))
                    try WindowCapture.writePNG(image, to: file)
                    fresh = file
                    try Task.checkCancellation()
                    path = file.path
                } else if let origin, let webAddress {
                    says = SnailLines.reloading(webAddress.host ?? "the page")
                    let shots = try await retake(origin, at: webAddress)
                    try Task.checkCancellation()
                    // The page may be shorter now: the last screen stands in for one that has gone.
                    guard let shot = shots.indices.contains((origin.slice ?? 1) - 1) ? shots[(origin.slice ?? 1) - 1] : shots.last else {
                        throw WebCapture.Failure.nothingCaptured(nil)
                    }
                    let file = URL(fileURLWithPath: Recheck.capturePath(replacing: oldPath, stamp: Int(Date().timeIntervalSince1970)))
                    try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
                    try FileManager.default.copyItem(at: shot, to: file)
                    fresh = file
                    path = file.path
                } else {
                    // The owner may have saved a new version over the same file.
                    ImageCache.forget(oldPath)
                }
                let answer = try await ImageFiles.withReadableCopy(of: path) { readable in
                    try await TimeLimit.run(seconds: Self.callTimeLimit) {
                        try await Recheck.ask(imagePath: readable, screen: screen, snags: open, model: model, job: jobName)
                    }
                }
                try Task.checkCancellation()
                // Removed, or inspected afresh, while he was looking: this answer is about something else now.
                guard let current = book.room(roomID), current.stillMatches(asked: open.map(\.id)) else {
                    Self.discard(fresh)
                    return
                }
                guard answer.sameScreen else {
                    Self.discard(fresh)
                    says = SnailLines.differentScreen
                    return
                }
                if let fresh {
                    book.updateRoom(roomID) {
                        $0.imagePath = fresh.path
                        if let origin { $0.web = origin }
                    }
                    ImageCache.forget(oldPath)
                    if fresh.path != oldPath, Recheck.isOwnRecapture(oldPath) { try? FileManager.default.removeItem(atPath: oldPath) }
                }
                var ticked = 0
                var disproved = 0
                book.updateRoom(roomID) { room in
                    ticked = room.apply(answer, asked: open.map(\.id))
                    // He has looked and it's still there: the agent's word no longer stands, and the
                    // snag goes back on its list.
                    disproved = room.withdrawClaims(among: open.map(\.id))
                }
                // Gone after a fix: it was real enough for someone to change code for it.
                if let after = book.room(roomID), !SampleScreen.isSample(after) {
                    for snag in after.snags where snag.status == .fixed && open.contains(where: { $0.id == snag.id }) {
                        try? rulings.record(snag, on: after, job: jobName.isEmpty ? "New job" : jobName, verdict: .real, by: .lookAgain)
                    }
                }
                stillThere += disproved
                says = SnailLines.rechecked(fixed: ticked, left: book.room(roomID)?.openSnags.count ?? 0)
                reflectWatched()
            } catch let failure as WebCapture.Failure {
                Self.discard(fresh)
                let where_ = webAddress.map { address in
                    guard let host = address.host else { return address.absoluteString }
                    return address.port.map { "\(host):\($0)" } ?? host
                } ?? "the page"
                problem = "Couldn't load \(where_) to look again. \(failure.localizedDescription) If your dev server isn't running, start it; to use a different address, choose Change local address on the job."
            } catch {
                Self.discard(fresh)
                if let failure = CallProblem(error) { problem = failure.message }
            }
        }
    }

    // MARK: Looking again at a web page

    /// One load of a page serves every screen of it that is being looked at again just now.
    private var retakes: [String: Task<[URL], Error>] = [:]

    private func retake(_ origin: WebOrigin, at address: URL) async throws -> [URL] {
        let key = "\(address.absoluteString)|\(origin.pageKey)"
        if let running = retakes[key] { return try await running.value }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("snag-retake-\(UUID().uuidString)", isDirectory: true)
        let task = Task { try await WebCapture.retake(origin, at: address, into: folder) }
        retakes[key] = task
        // Kept long enough for the other screens of the page to use, then cleared away.
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(90))
            self?.retakes[key] = nil
            try? FileManager.default.removeItem(at: folder)
        }
        do {
            return try await task.value
        } catch {
            retakes[key] = nil
            throw error
        }
    }

    /// Where the open job's site runs on this Mac. Asked for once, then kept on the job.
    private func localAddress(asking: Bool) -> String? {
        if let kept = job.localAddress, WebShot.address(from: kept) != nil { return kept }
        return asking ? askLocalAddress() : nil
    }

    @discardableResult
    private func askLocalAddress() -> String? {
        guard let typed = Self.askForText(
            title: "Where does \(job.displayName) run on this Mac?",
            detail: "After a fix he loads the page again from here, because a fix shows on your own machine before it's live. Give your dev server's address. It's kept for this job.",
            value: job.localAddress ?? "localhost:3000", button: "Use it") else { return nil }
        guard WebShot.address(from: typed) != nil else {
            problem = WebShot.addressProblem(typed) ?? "That isn't a web address."
            return nil
        }
        book.setLocalAddress(typed.trimmingCharacters(in: .whitespaces), for: book.openID)
        return job.localAddress
    }

    func changeLocalAddress() {
        clearMessages()
        askLocalAddress()
    }

    // MARK: What an agent reported, in one go

    /// Open snags on this job an agent says it has fixed.
    var claimedCount: Int { round.rooms.reduce(0) { $0 + $1.snags.filter(\.isClaimed).count } }
    private var claimedRooms: [Room] { round.rooms.filter { $0.state == .done && $0.snags.contains(where: \.isClaimed) } }
    var claimedRoomCount: Int { claimedRooms.count }
    @Published private(set) var checkingClaims = false
    /// Reported fixes a look again found still there, counted across one "Check them".
    private var stillThere = 0

    /// Take the agent's word: every snag it reported fixed is ticked off, and kept as a real fault.
    func acceptClaims() {
        let claimed = round.rooms.flatMap { room in room.snags.filter(\.isClaimed).map { (room.id, $0.id) } }
        guard !claimed.isEmpty else { return }
        for (room, snag) in claimed { mark(snag, in: room, as: .fixed) }
        says = SnailLines.accepted(claimed.count)
    }

    /// Open snags on this job an agent doubts are snags, waiting for the owner's ruling.
    var queriedCount: Int { round.rooms.reduce(0) { $0 + $1.snags.filter(\.isQueried).count } }

    /// Agree with every query on this job in one go: each is dismissed as not a snag, as if pressed.
    func agreeWithQueries() {
        let queried = round.rooms.flatMap { room in room.snags.filter(\.isQueried).map { (room.id, $0.id) } }
        guard !queried.isEmpty else { return }
        for (room, snag) in queried { mark(snag, in: room, as: .notASnag) }
        says = SnailLines.agreed(queried.count)
    }

    /// Look again at every screen with a reported fix, one after another: one Claude Code call each.
    func checkClaims() {
        let rooms = claimedRooms
        guard !rooms.isEmpty, !checkingClaims else { return }
        clearMessages()
        // Asked once here, not once a screen.
        if rooms.contains(where: { $0.webOrigin != nil && $0.id != currentWatched }), localAddress(asking: true) == nil { return }
        checkingClaims = true
        stillThere = 0
        Task {
            defer { checkingClaims = false }
            for room in rooms {
                recheck(room.id)
                await recheckTasks[room.id]?.value
                // A dev server that's down fails every screen the same way: stop at the first.
                if problem != nil { return }
            }
            says = stillThere == 0 ? SnailLines.claimsHeld : SnailLines.claimsLeft(stillThere)
        }
    }

    /// A fresh capture that won't be used.
    private static func discard(_ file: URL?) {
        if let file { try? FileManager.default.removeItem(at: file) }
    }

    /// True for a moment after the job sheet is copied, so the copy button can say so whether it was
    /// pressed or the menu was used.
    @Published private(set) var justCopied = false
    private var copiedReset: Task<Void, Never>?

    /// True for a moment after the hand-over prompt went onto the clipboard.
    @Published private(set) var justHanded = false
    private var handedReset: Task<Void, Never>?

    /// True when the job sheet went onto the clipboard.
    @discardableResult
    func copyJobSheet() -> Bool {
        clearMessages()
        guard ownRound.openCount > 0 else {
            notice = isShowingSample ? "Those are on his sample screen. Show him your app and there'll be a job sheet to copy." : "Nothing open to copy."
            return false
        }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(JobSheet.markdown(for: ownRound), forType: .string)
        says = SnailLines.copied
        copiedReset?.cancel()
        justCopied = true
        copiedReset = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1.8))
            guard !Task.isCancelled else { return }
            self?.justCopied = false
        }
        return true
    }

    /// Hand the open job's snags to whoever fixes them. By default that is a prompt on the clipboard for
    /// an agent that reaches Snag through its MCP server; in Settings it can be Claude Code in Terminal.
    func handToClaude() {
        clearMessages()
        guard ownRound.openCount > 0 else {
            notice = isShowingSample ? "Those are on his sample screen. Show him your app and he'll hand its snags over." : "Nothing open to hand over."
            return
        }
        guard Preferences.handOverInTerminal else {
            NSPasteboard.general.clearContents()
            let web = Preferences.agentsMayInspect && round.rooms.contains { $0.webOrigin != nil && !$0.openSnags.isEmpty }
            let simulator = Preferences.agentsMayInspect && round.rooms.contains { $0.simulator != nil && !$0.openSnags.isEmpty }
            NSPasteboard.general.setString(AgentServer.prompt(job: job.displayName, web: web, simulator: simulator), forType: .string)
            // Handing over is the owner asking for a round of work: the agent's allowance starts again.
            book.allowAgentScreens(for: book.openID)
            says = SnailLines.promptCopied
            if !Preferences.agentSetUp {
                notice = "Prompt copied. Your agent has to be connected to Snag first: Settings › Agents has the one line to add."
            }
            handedReset?.cancel()
            justHanded = true
            handedReset = Task { [weak self] in
                try? await Task.sleep(for: .seconds(1.8))
                guard !Task.isCancelled else { return }
                self?.justHanded = false
            }
            return
        }
        var folder = job.projectFolder
        if let chosen = folder, !Handoff.isFolder(chosen) {
            folder = chooseProject(gone: chosen)
        } else if folder == nil {
            folder = chooseProject()
        }
        guard let folder else { return }
        do {
            let command = try Handoff.prepare(round: ownRound, job: job.name.isEmpty ? nil : job.name, projectFolder: folder, claude: ClaudeCLI.locate())
            guard NSWorkspace.shared.open(command) else {
                problem = "Couldn't open Terminal. The hand-over is ready at \(command.path); open it from Finder."
                return
            }
            says = SnailLines.handedOver(URL(fileURLWithPath: folder).lastPathComponent)
        } catch {
            problem = "Couldn't write the job sheet: \(error.localizedDescription)"
        }
    }

    /// Choose the open job's project folder. `gone` is the one chosen before, since moved or deleted.
    @discardableResult
    func chooseProject(gone: String? = nil) -> String? {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = false
        let whose = job.name.isEmpty ? "these screens come" : "\(job.name)'s screens come"
        if let gone {
            panel.message = "The project folder \(URL(fileURLWithPath: gone).lastPathComponent) isn't there any more. Choose the project \(whose) from. Claude Code opens there."
        } else {
            panel.message = "Choose the project folder \(whose) from. Claude Code opens there for this job."
        }
        // Start beside the last project chosen for any job: projects tend to live together.
        if let previous = (gone ?? Preferences.projectFolder).map({ URL(fileURLWithPath: $0) }) {
            let parent = previous.deletingLastPathComponent()
            if Handoff.isFolder(parent.path) { panel.directoryURL = parent }
        }
        panel.prompt = "Use this project"
        guard panel.runModal() == .OK, let url = panel.url else { return nil }
        Preferences.projectFolder = url.path
        book.setProjectFolder(url.path, for: book.openID)
        return url.path
    }

    // MARK: House rules

    /// Set to show the open job's house rules for editing.
    @Published var editingHouseRules = false

    func editHouseRules() {
        clearMessages()
        editingHouseRules = true
    }

    /// Kept on the open job, and sent with its inspections from the next screen he starts on.
    func saveHouseRules(_ text: String) {
        book.setHouseRules(text, for: book.openID)
        let count = HouseRules.lines(job.houseRules).count
        says = count == 0 ? SnailLines.houseRulesCleared : SnailLines.houseRulesKept(count)
    }

    // MARK: Jobs

    /// After the book has opened a job: bring the window round to it.
    private func showJob(_ id: Job.ID, from previous: Job.ID) {
        guard id != previous else { return }
        selectedRoom = round.rooms.first?.id
        selectedSnag = nil
    }

    func openJob(_ id: Job.ID) {
        guard id != book.openID, book.job(id) != nil else { return }
        clearMessages()
        putSampleAway()
        let before = book.openID
        book.open(id)
        showJob(id, from: before)
        says = round.rooms.isEmpty ? SnailLines.welcome : SnailLines.onJob(job.displayName, open: round.openCount)
    }

    func newJob() {
        clearMessages()
        putSampleAway()
        let before = book.openID
        showJob(book.openNew(), from: before)
        says = SnailLines.welcome
    }

    func renameJob() {
        guard let name = Self.askForText(title: "Rename this job", detail: "The name goes at the top of its job sheet.",
                                         value: job.name, button: "Rename") else { return }
        book.rename(book.openID, to: name)
    }

    /// Takes the open job away, with its screens and snag list. The screenshots themselves stay on disk.
    func deleteJob() {
        let id = book.openID
        let alert = NSAlert()
        alert.messageText = "Delete the job \(job.displayName)?"
        alert.informativeText = "This takes its \(round.rooms.count == 1 ? "screen" : "\(round.rooms.count) screens") and snag list off Snag. The screenshots stay where they are, and your \"not a snag\" decisions are kept."
        alert.addButton(withTitle: "Delete job")
        alert.addButton(withTitle: "Cancel")
        alert.buttons.first?.hasDestructiveAction = true
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        clearMessages()
        if watchJob == id { watcher.stop() }
        for room in round.rooms {
            recheckTasks[room.id]?.cancel()
            ImageCache.forget(room.imagePath)
        }
        book.remove(id)
        selectedRoom = round.rooms.first?.id
        selectedSnag = nil
        says = round.rooms.isEmpty ? SnailLines.welcome : SnailLines.onJob(job.displayName, open: round.openCount)
    }

    /// A browser or the Simulator shows anybody's screens, so the owner says which job a window is for.
    /// Nil when they cancel.
    private func askWhichJob(for entry: WindowList.Entry) -> String? {
        let names = book.jobs.map(\.name).filter { !$0.isEmpty }
        let suggestion = JobSource.suggestion(app: entry.app, title: entry.title, jobs: names, open: job.name)
        return Self.askForText(title: "Which job is this window for?",
                               detail: "\(entry.app) can show any app or site, so he can't tell from the window. Its screens go on this job's snag list.",
                               value: suggestion, choices: names, button: "Watch")
    }

    /// One line of text from the owner. Nil when they cancel or leave it empty.
    private static func askForText(title: String, detail: String, value: String, choices: [String] = [], button: String) -> String? {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = detail
        let field = NSComboBox(frame: NSRect(x: 0, y: 0, width: 260, height: 26))
        field.addItems(withObjectValues: choices)
        field.hasVerticalScroller = choices.count > 8
        field.isButtonBordered = !choices.isEmpty
        field.completes = true
        field.stringValue = value
        field.placeholderString = "Job name"
        alert.accessoryView = field
        alert.addButton(withTitle: button)
        alert.addButton(withTitle: "Cancel")
        alert.window.initialFirstResponder = field
        guard alert.runModal() == .alertFirstButtonReturn else { return nil }
        let text = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? nil : text
    }

    func signOff() {
        guard round.canSignOff else { return }
        clearMessages()
        round.signedOffAt = Date()
        says = SnailLines.signedOff
    }
}

/// Small settings, kept in the app's defaults.
enum Preferences {
    private static let defaults = UserDefaults.standard

    /// Whether he's already shown his sample screen on a first visit.
    static var welcomed: Bool {
        get { defaults.bool(forKey: "welcomed") }
        set { defaults.set(newValue, forKey: "welcomed") }
    }

    /// The owner has seen what an inspection costs and started one. Asked once, before the first.
    static var costAgreed: Bool {
        get { defaults.bool(forKey: "costAgreed") }
        set { defaults.set(newValue, forKey: "costAgreed") }
    }

    /// Inspect every new screen of a watched window without being asked. Off: the owner clicks him.
    static var watchAutomatically: Bool {
        get { defaults.bool(forKey: "watchAutomatically") }
        set { defaults.set(newValue, forKey: "watchAutomatically") }
    }

    /// A Claude Code model alias ("sonnet", "opus", "haiku"), or nil for Claude Code's own choice.
    static var model: String? {
        get { defaults.string(forKey: "model").flatMap { $0.isEmpty ? nil : $0 } }
        set { defaults.set(newValue ?? "", forKey: "model") }
    }

    static let screenLimitRange = 1...500

    /// New screens he'll inspect in one watch before pausing, and the most added from files in one go.
    static var screenLimit: Int {
        get {
            let value = defaults.integer(forKey: "screenLimit")
            return value > 0 ? min(max(value, screenLimitRange.lowerBound), screenLimitRange.upperBound) : 40
        }
        set { defaults.set(newValue, forKey: "screenLimit") }
    }

    /// Hand over by opening Claude Code in Terminal, not by copying a prompt for an agent.
    static var handOverInTerminal: Bool {
        get { defaults.bool(forKey: "handOverInTerminal") }
        set { defaults.set(newValue, forKey: "handOverInTerminal") }
    }

    /// The owner has copied the line that connects an agent to Snag, so stop reminding them.
    static var agentSetUp: Bool {
        get { defaults.bool(forKey: "agentSetUp") }
        set { defaults.set(newValue, forKey: "agentSetUp") }
    }

    /// Whether an agent may have him capture and inspect pages, and check its fixes, by itself.
    static var agentsMayInspect: Bool {
        get { defaults.object(forKey: "agentsMayInspect") as? Bool ?? true }
        set { defaults.set(newValue, forKey: "agentsMayInspect") }
    }

    /// The most screens an agent may have inspected on one job before the owner is asked.
    static var agentScreenLimit: Int {
        get {
            let value = defaults.integer(forKey: "agentScreenLimit")
            return value > 0 ? min(max(value, AgentWork.limitRange.lowerBound), AgentWork.limitRange.upperBound) : AgentWork.defaultLimit
        }
        set { defaults.set(newValue, forKey: "agentScreenLimit") }
    }

    static var projectFolder: String? {
        get { defaults.string(forKey: "projectFolder").flatMap { $0.isEmpty ? nil : $0 } }
        set { defaults.set(newValue ?? "", forKey: "projectFolder") }
    }
}
