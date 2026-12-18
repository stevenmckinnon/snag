import AppKit
import Combine
import SwiftUI
import UniformTypeIdentifiers
import SnagCore

@MainActor
final class AppModel: ObservableObject {
    /// Every job. The window shows the open one. Every change is saved a moment later, off the main
    /// thread, with changes close together going in one write (`JobSaver`).
    @Published private(set) var book = JobBook() {
        didSet {
            saver.schedule(book)
            if isLive, book.waitingOnOwner != oldValue.waitingOnOwner { updateBadge() }
        }
    }
    /// True for the app's own model, false for an offline render: only the real one touches the Dock.
    private let isLive: Bool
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
    /// True while he's watching a window from his perch. For the menus, which watch the model only.
    @Published private(set) var isWatching = false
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
    private let saver: JobSaver
    /// Why the jobs file mustn't be saved over this session, if it mustn't.
    private(set) var readOnly: JobStore.ReadOnly?
    /// The job the watched window's screens go on, even if the owner opens another meanwhile.
    private var watchJob: Job.ID?
    /// The inspection running on each screen. Stopped when its screen is removed, its job deleted or
    /// the walk-round started over, and when Snag quits, so nobody pays for an answer nobody will see.
    /// Each with a token of its own: a call stopped and replaced on the same screen (Stop then Carry
    /// On, Remove then Undo, Try Again) must not take its replacement's place when it winds down.
    private var inspections: [Room.ID: (token: UUID, task: Task<Void, Never>)] = [:]
    private var recheckTasks: [Room.ID: (token: UUID, task: Task<RecheckOutcome, Never>)] = [:]
    /// How many screenshots Claude looks at at once.
    private let width = 3
    /// The longest one Claude Code call may take before he gives up on it.
    nonisolated static let callTimeLimit: Double = 180

    init(notSnags: NotSnagStore = NotSnagStore(), store: JobStore = JobStore(),
         taste: TasteStore = TasteStore(), restore: Bool = true) {
        self.notSnags = notSnags
        self.store = store
        self.isLive = restore
        self.saver = JobSaver(store: store)
        self.taste = taste
        // The inbox sits beside the jobs it is about, so a test launch never reads the owner's.
        self.rulings = RulingStore(folder: store.file.deletingLastPathComponent().appendingPathComponent("rulings", isDirectory: true))
        self.inbox = ClaimInbox(folder: store.file.deletingLastPathComponent().appendingPathComponent("inbox", isDirectory: true))
        self.requests = RequestBox(folder: store.file.deletingLastPathComponent().appendingPathComponent("requests", isDirectory: true))
        if restore {
            // A save that fails is said, and stays said until one works.
            saver.onWrite = { [weak self] failure in
                Task { @MainActor in
                    self?.saveProblem = failure.map { "Snag couldn't save its jobs: \($0) Your latest changes may be lost if Snag closes." }
                }
            }
        }
        if restore {
            let saved = store.restore()
            book = saved.book
            if !round.rooms.isEmpty {
                selectedRoom = round.rooms.first?.id
                says = SnailLines.pickedUp(open: round.openCount)
            }
            notice = Self.restoreNotice(saved)
            // A damaged "not a snag" list is kept aside, and the owner told where.
            if saved.readOnly == nil, let kept = notSnags.keepDamagedAside() {
                notice = [notice, NotSnagStore.keptAsideNotice(kept)].compactMap { $0 }.joined(separator: " ")
            }
            // Anything left out was copied aside inside `restore`, before this point: no save can
            // come before it. A file that couldn't be, or a newer Snag's, is never saved over.
            readOnly = saved.readOnly
            saver.blocked = saved.readOnly != nil
            // What could be read is saved now, so the next launch doesn't copy the same file aside again.
            if saved.partlyRead, saved.readOnly == nil { saver.schedule(book) }
        }
        // Someone who has had screens inspected already knows what it costs.
        if restore, !Preferences.costAgreed, book.jobs.contains(where: { $0.round.rooms.contains { $0.state == .done && !SampleScreen.isSample($0) } }) {
            Preferences.costAgreed = true
        }
        refreshSetup()
        if restore {
            watchUndo()
            keepEarlierRulings()
            watchInbox()
            watchRequests()
        }
        // Closing the window while he's watching leaves him on his perch; otherwise it quits Snag.
        if restore {
            AppDelegate.isWatching = { [weak self] in self?.watcher.window != nil }
            AppDelegate.beforeQuit = { [weak self] in self?.quitting() }
            // An update waits for anything that's running: each inspection is a paid call, and an
            // agent may be waiting on work.
            Updater.isBusy = { [weak self] in
                guard let self else { return false }
                return !self.rechecking.isEmpty || !self.inspections.isEmpty || self.agentWork != nil || !self.agentQueue.isEmpty
                    || self.checkingClaims || self.webCapturesRunning > 0
                    || self.book.jobs.contains { $0.round.rooms.contains { $0.state == .inspecting } }
            }
            // A second copy of Snag opened on the same folder asks this one to come forward, and quits.
            DistributedNotificationCenter.default().addObserver(forName: InstanceLock.comeForward, object: AppFolders.support.path,
                                                                queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.comeForward() }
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
        watcher.$window.map { $0 != nil }.removeDuplicates().assign(to: &$isWatching)
        if restore { updateBadge() }
        watcher.onNewScreen = { [weak self] url in self?.watcherSaw(url) }
        watcher.onRevisit = { [weak self] index in self?.watcherReturned(to: index) }
        watcher.takenNames = { [weak self] in Set(self?.round.rooms.map(\.label) ?? []) }
        watcher.onStop = { [weak self] reason in
            self?.currentWatched = nil
            self?.watchJob = nil
            self?.says = reason ?? SnailLines.stoppedWatching
        }
    }

    static func restoreNotice(_ saved: JobStore.Restored) -> String? {
        let place = saved.keptAside.map { ($0.path as NSString).abbreviatingWithTildeInPath }
        switch saved.readOnly {
        case .newer:
            return "These jobs were saved by a newer Snag than this one. This copy shows them but saves no changes, so nothing of the newer one's is lost. Update Snag to work on them."
        case .cantKeepAside:
            return saved.partlyRead
                ? "Some of last time's jobs couldn't be read, and Snag couldn't keep a copy of the file first, so it saves no changes this time. Quit Snag and check its folder in Application Support."
                : "Last time's jobs file is there but couldn't be read, so Snag saves no changes over it this time. Quit Snag and check its folder in Application Support."
        case nil: break
        }
        if let place {
            return saved.partlyRead
                ? "Some of last time's jobs couldn't be read, so they're left out. The whole file as it was is kept at \(place)."
                : "Last time's jobs couldn't be read, so this is a fresh start. The old file is kept at \(place)."
        }
        if saved.sortedFromOneList {
            let names = saved.book.jobs.map(\.displayName).joined(separator: ", ")
            return "Your screens are sorted into jobs now, one per app: \(names). Switch between them in the sidebar."
        }
        switch saved.missing.count {
        case 0: return nil
        case 1: return "\(URL(fileURLWithPath: saved.missing[0]).lastPathComponent) isn't there just now, so he can't look at it. Its screen and snags are kept: if it was on a drive that isn't connected, connect it, or remove the screen."
        default: return "\(saved.missing.count) screenshots aren't there just now, so he can't look at them. Their screens and snags are kept: if they were on a drive that isn't connected, connect it, or remove the screens."
        }
    }

    /// Snag is quitting: stop every paid call so no Claude Code process runs on without it, and make
    /// the last save.
    func quitting() {
        let running = inspections.values.map { $0.task.cancel } + recheckTasks.values.map { $0.task.cancel }
        inspections = [:]
        running.forEach { $0() }
        agentWork?.cancel()
        stopTouching()
        // Screens he hadn't finished would read to an agent as still going while Snag is closed.
        var closing = book
        closing.interruptUnfinished()
        if closing != book { book = closing }
        saver.flush()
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
            // A job nobody has named yet is named from where the screenshots came from, so the
            // job sheet and an agent don't get "New job".
            if !plan.paths.isEmpty { book.nameFromScreenshots(plan.paths, for: book.openID) }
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
        // Each new screen remembers the page, size and place it was taken at, for a look again. In one
        // change, not one a screen.
        var marked = round
        for index in marked.rooms.indices where marked.rooms[index].web == nil {
            if let origin = origins[URL(fileURLWithPath: marked.rooms[index].imagePath).standardizedFileURL.path] {
                marked.rooms[index].web = origin
            }
        }
        if marked != round { round = marked }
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
        round.signOff = nil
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
        // Any held back by an earlier "Not now" go too: this is the go-ahead for them.
        book.release(job: nil)
        inspect()
    }

    /// "Not now" on the cost card: nothing is sent. The waiting screens are held back, so the card goes
    /// away; Carry On Inspecting brings it back for them, and new screens bring it back for themselves.
    func declineCost() {
        guard awaitingGoAhead else { return }
        clearMessages()
        book.hold(job: nil)
        awaitingGoAhead = false
        says = SnailLines.notNow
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
        // An update waits while a capture is under way.
        webCaptureStarted()
        Task {
            defer { webCaptureEnded() }
            do {
                let shots = try await Task.detached { try SimulatorCapture.capture(SimulatorCapture.booted()) }.value
                let ids = add(shots.map(\.file))
                // Each screen remembers which simulator it came from, so a look again can capture
                // that device afresh rather than re-read a picture that can't have changed.
                let names = Dictionary(shots.map { ($0.file.standardizedFileURL.path, $0.device.name) }, uniquingKeysWith: { first, _ in first })
                var marked = book
                for id in ids {
                    marked.updateRoom(id) { room in
                        if room.simulator == nil { room.simulator = names[URL(fileURLWithPath: room.imagePath).standardizedFileURL.path] }
                    }
                }
                if marked != book { book = marked }
            } catch {
                problem = error.localizedDescription
            }
        }
    }

    /// Take a screen off its job. Undoable (Remove Screen): the screen comes back in its place with
    /// its snags. Its screenshot is never deleted here, so it is still there for the undo.
    func remove(_ id: Room.ID) {
        recheckTasks[id]?.task.cancel()
        let wasInspecting = cancelInspections([id])
        guard let jobID = book.jobID(forRoom: id) else { return }
        let signedOff = book.job(jobID)?.round.signOff
        var changed = book
        guard let removed = changed.removeRoom(id) else { return }
        ImageCache.forget(removed.room.imagePath)
        book = changed
        if !SampleScreen.isSample(removed.room) {
            let manager = undoManager
            manager.registerUndo(withTarget: self) { model in
                model.putRemovedBack(removed.room, at: removed.index, in: jobID, signedOff: signedOff, manager: manager)
            }
            manager.setActionName("Remove Screen")
        }
        if selectedRoom == id {
            selectedRoom = round.rooms.first?.id
            selectedSnag = nil
        }
        if round.rooms.isEmpty {
            says = SnailLines.welcome
            clearMessages()
        }
        // Its place goes to the next screen waiting.
        if wasInspecting { inspect() }
    }

    /// Undoing Remove Screen. Redo removes it again.
    private func putRemovedBack(_ room: Room, at index: Int, in jobID: Job.ID, signedOff: SignOff?, manager: UndoManager) {
        var changed = book
        guard changed.restore(room, at: index, in: jobID) else { return }
        changed.setSignOff(signedOff, for: jobID)
        book = changed
        if jobID == book.openID {
            selectedRoom = room.id
            selectedSnag = nil
            updateLine()
        }
        manager.registerUndo(withTarget: self) { model in
            if model.book.jobID(forRoom: room.id) != jobID { return }
            model.remove(room.id)
        }
        manager.setActionName("Remove Screen")
        // Taken off while queued, it goes back in the queue. Taken off mid-call, it comes back held:
        // no paid call starts by itself on an undo.
        if book.room(room.id)?.isQueued == true { inspect() } else if book.room(room.id)?.isHeld == true { updateLine() }
    }

    /// Stop the inspections running on these screens. True if any was.
    @discardableResult
    private func cancelInspections(_ ids: some Sequence<Room.ID>) -> Bool {
        var stopped = false
        for id in ids {
            if let running = inspections.removeValue(forKey: id) {
                running.task.cancel()
                stopped = true
            }
        }
        return stopped
    }

    /// Stop the looks again running on these screens.
    private func stopRechecks(_ ids: some Sequence<Room.ID>) {
        for id in ids {
            recheckTasks.removeValue(forKey: id)?.task.cancel()
            rechecking.remove(id)
        }
    }

    /// The open job starts afresh. Only its own screens' calls are stopped: other jobs' carry on.
    func startOver() {
        let mine = round.rooms.map(\.id)
        cancelInspections(mine)
        stopRechecks(mine)
        watcher.stop()
        watchedRooms = []
        round = WalkRound()
        inspect()
        selectedRoom = nil
        selectedSnag = nil
        notice = nil
        problem = nil
        awaitingGoAhead = false
        says = SnailLines.welcome
        // What was ruled on screens that have gone can't be put back on them.
        undoManager.removeAllActions(withTarget: self)
    }

    /// The title of the dialog that asks before Start over.
    var startOverTitle: String { "Start \"\(job.displayName)\" over?" }

    // MARK: Stopping and carrying on

    /// Screens on the open job held back (Stop Inspecting, or "Not now" on the cost), not started.
    var heldCount: Int { round.heldCount }
    /// True when the open job has screens held back.
    var isHeld: Bool { heldCount > 0 }

    /// True when something on the open job is being inspected, queued, or looked at again: what Stop
    /// Inspecting would stop.
    /// Not while the cost card is up: nothing is running, and its "Not now" is the way to hold them.
    var canStopInspecting: Bool {
        guard !awaitingGoAhead else { return false }
        return round.rooms.contains { $0.state == .inspecting || $0.isQueued || rechecking.contains($0.id) }
    }

    /// Stop the paid calls on the open job without losing anything: calls running now are cancelled
    /// and their screens go back to waiting, held, with every other waiting screen, until Carry On.
    /// Other jobs carry on. Screens added afterwards aren't held.
    func stopInspecting() {
        guard canStopInspecting else { return }
        clearMessages()
        let mine = Set(round.rooms.map(\.id))
        let running = mine.filter { inspections[$0] != nil }
        cancelInspections(running)
        stopRechecks(mine)
        var changed = book
        changed.holdInspecting(running)
        changed.hold(job: changed.openID)
        book = changed
        says = SnailLines.stopped(heldCount)
        reflectWatched()
        // Their places go to other jobs' screens, if any are waiting.
        inspect()
    }

    /// Put the open job's held screens back in the queue.
    func carryOnInspecting() {
        guard isHeld, refuseWhileReadOnly() else { return }
        clearMessages()
        book.release(job: book.openID)
        inspect()
    }

    // MARK: Inspecting

    func inspect() {
        guard book.hasWaiting else {
            awaitingGoAhead = false
            return
        }
        // Nothing he found could be kept: no paid call. The banner says why.
        guard readOnly == nil else {
            awaitingGoAhead = false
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
        // A fresh run: what went wrong in the last one is out of date.
        if inspections.isEmpty { problem = nil }
        // Up to `width` at once, each its own task so it can be stopped on its own.
        while inspections.count < width, let next = claimNextWaiting() {
            let rubric = currentRubric(job: next.jobID), model = Preferences.model
            let token = UUID()
            inspections[next.id] = (token, Task { [weak self] in
                let (id, result, print) = await Self.look(at: next, rubric: rubric, model: model)
                self?.inspected(id, result, print: print, token: token)
            })
        }
        updateLine()
    }

    private func inspected(_ id: Room.ID, _ result: Result<ClaudeCLI.Reply, Error>, print: String? = nil, token: UUID) {
        // Stopped (its screen removed, its job deleted, started over), or stopped and started afresh:
        // the answer is about nothing now, and a newer call on the screen is left alone.
        guard inspections[id]?.token == token else { return }
        inspections[id] = nil
        // The screen may be on a job that isn't open any more: the answer still goes to it.
        switch result {
        case .success(let reply):
            book.updateRoom(id) { room in
                // What the owner wrote in on this screen stays.
                room.takeKeepingOwnerSnags(reply)
                // The picture as he saw it, so a look again at the same unchanged file is refused.
                room.inspectedPrint = print
            }
        case .failure(let error):
            let failure = CallProblem(error) ?? CallProblem(message: WalkRoundStore.interrupted, stopsTheRest: false)
            if book.updateRoom(id, { $0.state = .failed(failure.message) }) { problem = failure.message }
            if failure.stopsTheRest {
                book.failWaiting(failure.message)
                // Signed out, or out of usage: ask Claude Code again, so the sign-in card shows if it's that.
                checkSetup()
            }
        }
        reflectWatched()
        // The next screen waiting, if there is one.
        inspect()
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

    private nonisolated static func look(at room: (id: Room.ID, path: String, job: String, jobID: Job.ID), rubric: Rubric, model: String?) async -> (Room.ID, Result<ClaudeCLI.Reply, Error>, String?) {
        // Taken before the call: what he is sent is what it describes.
        let print = FilePrint.of(room.path)
        do {
            let reply = try await ImageFiles.withReadableCopy(of: room.path) { path in
                try await TimeLimit.run(seconds: callTimeLimit) {
                    try await ClaudeCLI.inspect(imagePath: path, rubric: rubric, model: model, job: room.job)
                }
            }
            return (room.id, .success(reply), print)
        } catch {
            return (room.id, .failure(error), nil)
        }
    }

    func retry(_ id: Room.ID) {
        clearMessages()
        guard refuseWhileReadOnly() else { return }
        reset(id)
        inspect()
    }

    /// Every screen that couldn't be inspected, again.
    func retryFailed() {
        clearMessages()
        guard refuseWhileReadOnly() else { return }
        for room in round.rooms where room.hasFailed { reset(room.id) }
        inspect()
    }

    /// What he says when asked for a paid call whose answer couldn't be kept.
    static let readOnlyRefusal = "Nothing can be kept just now, so he won't inspect. The note at the top says why."

    /// True when a paid call may be made. While nothing can be saved, says why and gives false.
    private func refuseWhileReadOnly() -> Bool {
        guard readOnly != nil else { return true }
        problem = Self.readOnlyRefusal
        return false
    }

    /// Back in the queue, its old snags cleared. Not a screen whose screenshot isn't there: that would
    /// lose its snags for an inspection that can't happen. False when it wasn't reset.
    @discardableResult
    private func reset(_ id: Room.ID) -> Bool {
        guard let index = round.rooms.firstIndex(where: { $0.id == id }),
              round.rooms[index].state != .inspecting, !rechecking.contains(id) else { return false }
        let path = round.rooms[index].imagePath
        guard FileManager.default.fileExists(atPath: path) else {
            problem = ImageFiles.Problem.gone(URL(fileURLWithPath: path).lastPathComponent).localizedDescription
            return false
        }
        var changed = round
        changed.rooms[index].state = .waiting
        changed.rooms[index].held = false
        changed.rooms[index].clearForFreshInspection()
        changed.signOff = nil
        round = changed
        return true
    }

    private func updateLine() {
        let total = round.rooms.count
        if !round.isInspecting, round.heldCount > 0 {
            says = SnailLines.stopped(round.heldCount)
        } else if round.isInspecting {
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
        var decisions: [RulingStore.Decision] = []
        for job in book.jobs {
            for room in job.round.rooms where !SampleScreen.isSample(room) {
                for snag in room.snags where snag.status != .open {
                    decisions.append(.init(snag, on: room, job: job.displayName, verdict: snag.status == .fixed ? .real : .notASnag, by: .owner))
                }
            }
        }
        // In one write, not one a snag.
        if !decisions.isEmpty { _ = try? rulings.record(decisions) }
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
    private var inboxWatch: FolderWatch?

    /// Take in whatever agents have reported through `Snag --mcp`, now and whenever more arrives.
    /// Not while the jobs can't be saved: the reports wait in the inbox for a copy that can keep them.
    private func watchInbox() {
        guard readOnly == nil else { return }
        inboxWatch = FolderWatch(folder: inbox.folder) { [weak self] in self?.takeClaims() }
        takeClaims()
    }

    private func takeClaims() {
        let claims = inbox.drain()
        guard !claims.isEmpty else { return }
        var fixed = 0, queried = 0
        // Every report in one change.
        var taken = book
        for claim in claims {
            let noted = taken.take(claim)
            if claim.kind == .query { queried += noted } else { fixed += noted }
        }
        if taken != book {
            book = taken
            // The reports have left the inbox: written now, not after the usual pause, so a crash
            // in between can't lose them.
            saver.flush()
        }
        guard fixed + queried > 0 else { return }
        says = SnailLines.agentSaid(fixed: fixed, queried: queried)
    }

    // MARK: What an agent asks him to do

    private let requests: RequestBox
    private var requestWatch: FolderWatch?
    private var agentQueue: [AgentRequest] = []
    private var agentWork: Task<Void, Never>?

    /// Take in requests left by `Snag --mcp` (inspect this page, look again at that job), now and
    /// whenever more arrive. One at a time: each drives the same capture window.
    private func watchRequests() {
        try? FileManager.default.createDirectory(at: requests.folder, withIntermediateDirectories: true)
        // Work a Snag that stopped (quit, crashed, killed) was in the middle of: the agent hears so now.
        requests.failWorking()
        requests.sweep()
        requestWatch = FolderWatch(folder: requests.folder) { [weak self] in self?.takeRequests() }
        takeRequests()
    }

    private func takeRequests() {
        let new = requests.drain()
        guard !new.isEmpty else { return }
        for request in new { requests.report(AgentStatus(.working, "Snag has it and will start shortly."), for: request.id) }
        agentQueue += new
        guard agentWork == nil else { return }
        startTouching()
        agentWork = Task { [weak self] in
            while let next = self?.nextAgentRequest() {
                guard let self else { return }
                self.agentInHand = next.id
                let status = await self.serve(next)
                // The agent reads jobs.json once it hears this: what it's told about must be on disk.
                await self.saver.flushed()
                self.requests.report(status, for: next.id)
                self.agentInHand = nil
            }
            self?.agentWork = nil
            self?.stopTouching()
        }
    }

    /// The request being served now, so its status can be kept fresh.
    private var agentInHand: UUID?
    private var toucher: Task<Void, Never>?

    /// While agent work runs, every half a minute: the statuses of the request in hand and those
    /// queued behind it are marked fresh, so a long inspection isn't reported to the agent as stopped.
    private func startTouching() {
        toucher?.cancel()
        toucher = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(30))
                guard !Task.isCancelled, let self else { return }
                let ids = [self.agentInHand].compactMap { $0 } + self.agentQueue.map(\.id)
                guard !ids.isEmpty else { continue }
                let box = self.requests
                await Task.detached { box.touch(ids) }.value
            }
        }
    }

    private func stopTouching() {
        toucher?.cancel()
        toucher = nil
    }

    private func nextAgentRequest() -> AgentRequest? {
        agentQueue.isEmpty ? nil : agentQueue.removeFirst()
    }

    private func serve(_ request: AgentRequest) async -> AgentStatus {
        if readOnly != nil {
            return AgentStatus(.failed, "Snag can't save its jobs just now (it says why in its window), so it is taking no work. Ask the owner to look at Snag.")
        }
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

    /// How many more screens an agent may have inspected on this job (nil: one not made yet) before
    /// the owner is asked: the lower of what's left on the job and what's left across every job.
    private func agentAllowance(on id: Job.ID?) -> Result<Int, AgentWork.Refusal> {
        AgentWork.allowance(job: id, in: book, limit: Preferences.agentScreenLimit)
    }

    private func agentScreensLeft(on id: Job.ID) -> Int {
        (try? agentAllowance(on: id).get()) ?? 0
    }

    /// True when an agent has used up what the owner allows on the open job.
    /// Also true when agents have used up the allowance across every job and this job has had some of
    /// it, since "Allow more" here gives that back.
    var agentAtLimit: Bool {
        let limit = Preferences.agentScreenLimit
        return job.agentScreens >= limit
            || (job.agentScreens > 0 && AgentWork.totalUsed(in: book) >= AgentWork.totalLimit(perJob: limit))
    }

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
        let left: Int
        switch agentAllowance(on: jobID) {
        case .failure(let refusal): return AgentStatus(.failed, refusal.message)
        case .success(let allowed): left = allowed
        }
        // An agent working on the site knows where it runs: keep it for the look agains to come.
        let host = url.port.map { "\(url.host ?? ""):\($0)" } ?? (url.host ?? "the page")
        if AgentWork.isLocal(url), job.localAddress == nil { book.setLocalAddress("\(url.scheme ?? "http")://\(host)", for: jobID) }

        let sizes = AgentWork.sizes(request.sizes)
        // The looks asked for: earlier screens in another look aren't these, and stay.
        let looks = request.look?.each
        let earlier = job.round.rooms.filter { room in
            room.webOrigin.map { AgentWork.samePage($0, as: url) && sizes.contains($0.size) && (looks?.contains($0.look) ?? true) } ?? false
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
        capture.wholePage = request.wholePage ?? true
        if let look = request.look { capture.appearance = look } else if let look = earlier.first?.webOrigin?.look { capture.appearance = look }
        // Stops once it has as many as the agent may have inspected, rather than capturing every
        // page, size and slice and throwing the rest away.
        capture.limit = left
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
            // Not screens the owner held back (Stop): those aren't coming, so the agent isn't kept waiting.
            ids.filter { id in book.room(id).map(AgentWork.unfinished) ?? false }.count
        }
        var waited = 0.0
        while unfinished() > 0, waited < AgentWork.answerAfter {
            requests.report(AgentStatus(.working, "Inspected \(ids.count - unfinished()) of \(ids.count) screens."), for: request.id)
            try? await Task.sleep(for: .seconds(0.5))
            waited += 0.5
        }
        let done = ids.compactMap { book.room($0) }
        if agentScreensLeft(on: jobID) == 0 { notes.append("That uses up what the owner allows an agent to have inspected on this job. A look_again will be refused until they allow more in Snag.") }
        return AgentStatus(.done, AgentWork.inspected(done, job: book.job(jobID)?.displayName ?? job.displayName, notes: notes,
                                                      onJob: book.job(jobID)?.round.rooms))
    }

    /// Capture what a running simulator is showing and inspect it. The agent drives the app; he looks.
    private func serveSimulator(_ request: AgentRequest) async -> AgentStatus {
        // A new job is only made once there is a screen to put on it.
        let target: AgentWork.Target
        switch AgentWork.simulatorTarget(named: request.job, in: book) {
        case .failure(let refusal): return AgentStatus(.failed, refusal.message)
        case .success(let found): target = found
        }
        let targetID: Job.ID? = { if case .job(let id) = target { return id } else { return nil } }()
        if case .failure(let refusal) = agentAllowance(on: targetID) { return AgentStatus(.failed, refusal.message) }

        let wanted = request.device
        let shots: [(device: SimulatorCapture.Device, file: URL)]
        do {
            shots = try await Task.detached {
                switch AgentWork.devices(wanted, from: try SimulatorCapture.running()) {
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
        while book.room(room.id).map({ $0.isQueued || $0.state == .inspecting }) ?? false, waited < AgentWork.answerAfter {
            try? await Task.sleep(for: .seconds(0.5))
            waited += 0.5
        }
        var notes: [String] = []
        if agentScreensLeft(on: jobID) == 0 { notes.append("That uses up what the owner allows an agent to have inspected on this job. Another will be refused until they allow more in Snag.") }
        return AgentStatus(.done, AgentWork.inspected(book.room(room.id).map { [$0] } ?? [], job: book.job(jobID)?.displayName ?? job.displayName,
                                                      notes: notes, simulator: true, onJob: book.job(jobID)?.round.rooms))
    }

    /// Look again at one simulator screen, which the agent says is back up: capture the device afresh
    /// and check the open snags on it. If something else is showing, nothing is decided.
    private func serveLookAgainAtSimulator(_ request: AgentRequest) async -> AgentStatus {
        let job: Job, room: Room
        switch AgentWork.screenToLookAgain(request.screen ?? "", in: book) {
        case .failure(let refusal): return AgentStatus(.failed, refusal.message)
        case .success(let found): (job, room) = found
        }
        if case .failure(let refusal) = agentAllowance(on: job.id) { return AgentStatus(.failed, refusal.message) }
        guard !rechecking.contains(room.id) else { return AgentStatus(.failed, "He is looking again at that screen already.") }
        let name = room.simulator ?? ""
        let file = URL(fileURLWithPath: Recheck.capturePath(replacing: room.imagePath, stamp: Int(Date().timeIntervalSince1970)))
        do {
            try await Task.detached {
                // The same device, so the screen is the same shape as the one he inspected.
                switch AgentWork.devices(name, from: try SimulatorCapture.running()) {
                case .failure(let refusal): throw refusal
                case .success(let devices):
                    guard let device = devices.first else { throw SimulatorCapture.Failure.noScreenshots }
                    try SimulatorCapture.capture(device, to: file)
                }
            }.value
        } catch let refusal as AgentWork.Refusal {
            return AgentStatus(.failed, "That screen was captured from \(name). \(refusal.message)")
        } catch {
            return AgentStatus(.failed, error.localizedDescription)
        }
        requests.report(AgentStatus(.working, "Captured \(name). Looking again."), for: request.id)
        let asked = Set(room.checkableSnags.map(\.id))
        let already = rechecking.contains(room.id)
        let outcome = await recheck(room.id, forAgent: true, shot: file).value
        // Only a call made for this agent counts against what it is allowed.
        if !already, outcome.paid { book.noteAgentScreens(1, for: job.id) }
        switch outcome {
        case .checked: break
        case .differentScreen: return AgentStatus(.failed, AgentWork.differentScreen(room))
        case .failed(let message, _): return AgentStatus(.failed, message)
        case .skipped(let why): return AgentStatus(.failed, why ?? "Nothing on that screen is open to check.")
        case .unchanged(let why): return AgentStatus(.failed, why)
        case .overtaken: return AgentStatus(.failed, "That screen was removed or inspected afresh while he looked again, so nothing was decided.")
        case .cancelled: return AgentStatus(.failed, "The look again was stopped before he finished.")
        }
        guard let now = book.room(room.id) else { return AgentStatus(.failed, "That screen has gone.") }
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
        let claimed = job.round.rooms.filter { $0.state == .done && $0.snags.contains { $0.isClaimed && !$0.raisedByOwner } }
        let ownerClaims = job.round.rooms.reduce(0) { $0 + $1.snags.filter { $0.isClaimed && $0.raisedByOwner }.count }
        var notes: [String] = []
        if ownerClaims > 0 { notes.append(Self.ownerClaimsNote(ownerClaims)) }
        guard !claimed.isEmpty else {
            return AgentStatus(.failed, ownerClaims > 0 ? notes.joined(separator: " ")
                               : "Nothing on \"\(job.displayName)\" is reported fixed. Use mark_fixed on what you fixed first, then look_again.")
        }
        let web = claimed.filter { $0.webOrigin != nil }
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
        let left: Int
        switch agentAllowance(on: job.id) {
        case .failure(let refusal): return AgentStatus(.failed, refusal.message)
        case .success(let allowed): left = allowed
        }
        let rooms = Array(web.prefix(left))
        if rooms.count < web.count { notes.append("\(web.count - rooms.count) more \(web.count - rooms.count == 1 ? "screen wasn't" : "screens weren't") looked at: the owner's limit for agents on this job is reached.") }

        var asked: [Room.ID: [Snag.ID]] = [:]
        for (index, room) in rooms.enumerated() {
            requests.report(AgentStatus(.working, "Looking again at screen \(index + 1) of \(rooms.count)."), for: request.id)
            asked[room.id] = room.checkableSnags.map(\.id)
            // Already being looked at again (the owner pressed it): wait for that one, and don't count it.
            let already = rechecking.contains(room.id)
            let outcome = await recheck(room.id, forAgent: true).value
            if !already, outcome.paid { book.noteAgentScreens(1, for: job.id) }
            switch outcome {
            // A dev server that's down fails every screen the same way: stop at the first.
            case .failed(let message, _): return AgentStatus(.failed, message)
            case .cancelled: return AgentStatus(.failed, "The look again was stopped before he finished.")
            case .checked, .differentScreen, .overtaken, .skipped, .unchanged: break
            }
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
        decide([(roomID, snagID)], as: status)
    }

    /// The owner's ruling on one or more snags on the open job: one change to the jobs, one write of
    /// the rulings and one of the "not a snag" list, however many there are. One undo step, named
    /// `action` (or after the ruling). Returns how many it found.
    @discardableResult
    private func decide(_ picks: [(room: Room.ID, snag: Snag.ID)], as status: SnagStatus, action: String? = nil,
                        forgetting: [NotSnagStore.Entry] = []) -> Int {
        var changed = round
        let signOffBefore = changed.signOff
        let wasSigned = changed.isSignedOff
        let result = changed.rule(picks, as: status, jobID: job.id, jobName: job.displayName, isSample: SampleScreen.isSample)
        guard result.found > 0 else { return 0 }
        notice = nil
        round = changed
        let (record, failure) = RulingRecord.commit(result, job: job.id, signOffBefore: signOffBefore, signOffAfter: changed.signOff,
                                                    notSnags: notSnags, rulings: rulings, forgetting: forgetting)
        if result.onSample, result.dismissed.isEmpty { says = SnailLines.sampleNoted }
        if wasSigned, !round.isSignedOff { says = Self.signOffGone }
        if !result.dismissed.isEmpty {
            if let failure {
                problem = "Couldn't save that to the \"not a snag\" list, so he may raise it again: \(failure.localizedDescription)"
            } else {
                says = SnailLines.noted
            }
        }
        if status != .open, let selectedSnag, picks.contains(where: { $0.snag == selectedSnag }) { self.selectedSnag = nil }
        reflectWatched()
        // Nothing on his sample is worth an undo step.
        if !result.before.isEmpty, !result.before.allSatisfy({ snap in book.room(snap.room).map(SampleScreen.isSample) ?? true }) {
            let name = action ?? { switch status { case .fixed: "Fixed"; case .notASnag: "Not a Snag"; case .open: "Reopen" } }()
            registerRuling(record, name: name, undoing: true, manager: undoManager)
        }
        return result.found
    }

    /// Undo for a ruling, and redo for its undo: each registers the other.
    private func registerRuling(_ record: RulingRecord, name: String, undoing: Bool, manager: UndoManager) {
        manager.registerUndo(withTarget: self) { model in
            model.replay(record, name: name, back: undoing, manager: manager)
        }
        manager.setActionName(name)
    }

    private func replay(_ record: RulingRecord, name: String, back: Bool, manager: UndoManager) {
        clearMessages()
        var changed = book
        do {
            if back { try record.undo(&changed, notSnags: notSnags, rulings: rulings) } else { try record.redo(&changed, notSnags: notSnags, rulings: rulings) }
        } catch {
            problem = "Couldn't change the \"not a snag\" list back: \(error.localizedDescription)"
        }
        if changed != book { book = changed }
        // Show what came back.
        if record.job == book.openID, let first = record.before.first, book.room(first.room) != nil {
            selectedRoom = first.room
            if record.before.count == 1 { selectedSnag = first.snag.id }
        }
        reflectWatched()
        updateLine()
        registerRuling(record, name: name, undoing: !back, manager: manager)
    }

    /// Undo for the owner's rulings and removals. The main window's own, so Edit › Undo and ⌘Z reach
    /// it; one the window hands over (`adoptUndoManager`) if it does; Snag's own until there is a window.
    var undoManager: UndoManager {
        if let adoptedUndo { return adoptedUndo }
        if let window = NSApp?.windows.first(where: { $0.title == "Snag" && $0.canBecomeMain }), let manager = window.undoManager { return manager }
        return ownUndo
    }
    private let ownUndo = UndoManager()
    private weak var adoptedUndo: UndoManager?

    // MARK: The Edit menu's Undo and Redo

    /// "Undo Fixed", "Redo Put Back": what Edit › Undo and Redo say, from whatever has the keys (a
    /// text field's own undo, or the window's rulings). Kept up to date as undo managers change.
    @Published private(set) var undoMenuTitle = "Undo"
    @Published private(set) var redoMenuTitle = "Redo"
    @Published private(set) var canUndo = false
    @Published private(set) var canRedo = false
    private var undoWatch: [NSObjectProtocol] = []

    /// The undo manager Edit › Undo acts on: the one the focused view or field would use, or the rulings'.
    private var menuUndoManager: UndoManager {
        NSApp?.keyWindow?.firstResponder?.undoManager ?? undoManager
    }

    /// Read the titles afresh. Changes only what has changed, so the menus aren't rebuilt for nothing.
    func refreshUndoMenu() {
        let manager = menuUndoManager
        let undo = manager.canUndo ? manager.undoMenuItemTitle : "Undo"
        let redo = manager.canRedo ? manager.redoMenuItemTitle : "Redo"
        if undo != undoMenuTitle { undoMenuTitle = undo }
        if redo != redoMenuTitle { redoMenuTitle = redo }
        if manager.canUndo != canUndo { canUndo = manager.canUndo }
        if manager.canRedo != canRedo { canRedo = manager.canRedo }
    }

    /// Edit › Undo: through the responder chain, so a text field undoes its own typing; the rulings'
    /// undo if nothing takes it (before there is a window).
    func undoFromMenu() {
        if NSApp.sendAction(Selector(("undo:")), to: nil, from: nil) == false, undoManager.canUndo { undoManager.undo() }
        refreshUndoMenu()
    }

    func redoFromMenu() {
        if NSApp.sendAction(Selector(("redo:")), to: nil, from: nil) == false, undoManager.canRedo { undoManager.redo() }
        refreshUndoMenu()
    }

    /// Follow every undo manager's changes, and the key window's, to keep the menu's titles right.
    private func watchUndo() {
        let center = NotificationCenter.default
        let names: [Notification.Name] = [.NSUndoManagerCheckpoint, .NSUndoManagerDidUndoChange, .NSUndoManagerDidRedoChange,
                                          .NSUndoManagerDidCloseUndoGroup, NSWindow.didBecomeKeyNotification]
        undoWatch = names.map { name in
            center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.refreshUndoMenu() }
            }
        }
    }

    /// The window's undo manager, from SwiftUI's `\.undoManager`, for the rulings to be undone with.
    func adoptUndoManager(_ manager: UndoManager?) {
        guard let manager, manager !== adoptedUndo else { return }
        adoptedUndo = manager
    }

    // MARK: Dismissed snags

    /// The snags on this screen the owner dismissed as not snags.
    func dismissedSnags(in room: Room) -> [Snag] {
        room.snags.filter { $0.status == .notASnag }
    }

    /// Put a dismissed snag back on its screen's list, open, and take that one dismissal off its job's
    /// "not a snag" list so he raises it again. Undoable.
    func putBack(_ snag: Snag) {
        guard snag.status == .notASnag, let room = round.rooms.first(where: { $0.snags.contains { $0.id == snag.id } }) else { return }
        clearMessages()
        let entry = NotSnagStore.Entry(line: NotSnagStore.line(for: snag), jobID: job.id, job: job.displayName)
        let wasSigned = round.isSignedOff
        guard decide([(room.id, snag.id)], as: .open, action: "Put Back", forgetting: SampleScreen.isSample(room) ? [] : [entry]) > 0 else { return }
        selectedRoom = room.id
        selectedSnag = snag.id
        says = wasSigned ? Self.signOffGone : SnailLines.putBack
    }

    /// How a look again came out, for whoever asked: an agent's request and "Check them" go by this,
    /// not by the message the window happens to show.
    enum RecheckOutcome: Equatable {
        /// He looked: this many ticked off, this many reported fixes found still there.
        case checked(ticked: Int, disproved: Int)
        /// The new capture was of another screen, so nothing was decided.
        case differentScreen
        /// The screen was removed or inspected afresh while he looked, so the answer was thrown away.
        /// `paid` when the Claude Code call had been made by then.
        case overtaken(paid: Bool)
        /// It couldn't be done. `paid` when a Claude Code call was made all the same.
        case failed(String, paid: Bool)
        /// Not started, and why (nil when there was simply nothing open to check).
        case skipped(String?)
        /// Not started: the picture he would read is the same file, unchanged since he looked. What
        /// to do instead.
        case unchanged(String)
        /// Stopped. `paid` when the Claude Code call had been made by then.
        case cancelled(paid: Bool)

        /// A Claude Code call was made for it.
        var paid: Bool {
            switch self {
            case .checked, .differentScreen: return true
            case .failed(_, let paid), .overtaken(let paid), .cancelled(let paid): return paid
            case .skipped, .unchanged: return false
            }
        }
    }

    /// Look at a screen again and tick off what's been fixed. If it's the screen on the watched window,
    /// take a new capture of it first; otherwise re-read the same file.
    /// `forAgent`: an agent asked, so the screen may be on a job that isn't open and the owner is
    /// never shown a dialog; the job's local address has to be known already.
    /// `shot`: a capture just taken of the screen as it is now (a simulator's), to check against. It is
    /// this call's to keep or delete.
    /// Returns the look again's task; one already running on the screen is returned as it is.
    @discardableResult
    func recheck(_ roomID: Room.ID, forAgent: Bool = false, shot: URL? = nil) -> Task<RecheckOutcome, Never> {
        func skip(_ why: String?) -> Task<RecheckOutcome, Never> {
            Self.discard(shot)
            return Task { .skipped(why) }
        }
        if let running = recheckTasks[roomID] {
            Self.discard(shot)
            return running.task
        }
        guard let room = book.room(roomID) else { return skip("That screen has gone.") }
        guard readOnly == nil else {
            if !forAgent { problem = Self.readOnlyRefusal }
            return skip(Self.readOnlyRefusal)
        }
        guard room.state == .done else { return skip("He hasn't finished inspecting that screen yet.") }
        // Only what he raised: the owner's own snags are never sent to him, and the owner checks them.
        let open = room.checkableSnags
        guard !open.isEmpty else {
            if !room.openSnags.isEmpty {
                if !forAgent { notice = Self.ownerSnagsOnly }
                return skip(AgentWork.ownerChecks)
            }
            return skip(nil)
        }
        clearMessages()
        let screen = room.screen
        let oldPath = room.imagePath
        let liveWindow = (roomID == currentWatched && !forAgent) ? watcher.window : nil
        // A web capture is taken again from where the owner's fix shows: their own machine.
        let origin = liveWindow == nil && shot == nil ? room.webOrigin : nil
        var webAddress: URL?
        if let origin {
            let local = forAgent ? book.jobID(forRoom: roomID).flatMap { book.job($0)?.localAddress } : localAddress(asking: true)
            guard let local, let address = origin.address(onLocal: local) else {
                return skip(forAgent ? "Say where that job runs on this Mac: call look_again again with address." : nil)
            }
            webAddress = address
        }
        // A simulator's screen is captured afresh from the same device, as the agent's look again does.
        let device = liveWindow == nil && shot == nil ? room.simulator : nil
        if liveWindow == nil, origin == nil, shot == nil, device == nil {
            guard FileManager.default.fileExists(atPath: oldPath) else {
                let message = "The screenshot for this screen isn't there any more, so he can't look again. Add a new screenshot of it."
                problem = message
                return skip(message)
            }
            // The same file again, unchanged since he looked: a paid call that can only say "still there".
            let watchedElsewhere = watcher.window != nil && watchedRooms.contains(roomID)
            if let refusal = LookAgain.refusal(for: room, currentPrint: FilePrint.of(oldPath), watched: watchedElsewhere) {
                // In his bubble he speaks for himself; an agent is told about him.
                if !forAgent { notice = LookAgain.said(refusal) }
                return Task { .unchanged(refusal) }
            }
        }
        rechecking.insert(roomID)
        says = SnailLines.lookingAgain
        let model = Preferences.model
        let jobName = book.jobName(forRoom: roomID)
        let token = UUID()
        let task = Task { () -> RecheckOutcome in
            var fresh: URL? = shot
            var asking = false
            defer {
                // A newer look again on the same screen is left alone.
                if recheckTasks[roomID]?.token == token {
                    rechecking.remove(roomID)
                    recheckTasks[roomID] = nil
                }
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
                } else if let device {
                    let file = URL(fileURLWithPath: Recheck.capturePath(replacing: oldPath, stamp: Int(Date().timeIntervalSince1970)))
                    do {
                        try await Task.detached {
                            switch AgentWork.devices(device, from: try SimulatorCapture.running()) {
                            case .failure(let refusal): throw refusal
                            case .success(let devices):
                                guard let found = devices.first else { throw SimulatorCapture.Failure.noScreenshots }
                                try SimulatorCapture.capture(found, to: file)
                            }
                        }.value
                    } catch let refusal as AgentWork.Refusal {
                        let message = "That screen was captured from \(device). \(refusal.message)"
                        problem = message
                        return .failed(message, paid: false)
                    } catch let failure as SimulatorCapture.Failure {
                        problem = failure.localizedDescription
                        return .failed(failure.localizedDescription, paid: false)
                    }
                    try Task.checkCancellation()
                    fresh = file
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
                // What he is about to read, kept on the screen once he has.
                let readPrint = FilePrint.of(path)
                let answer = try await ImageFiles.withReadableCopy(of: path) { readable in
                    asking = true
                    return try await TimeLimit.run(seconds: Self.callTimeLimit) {
                        try await Recheck.ask(imagePath: readable, screen: screen, snags: open, model: model, job: jobName)
                    }
                }
                try Task.checkCancellation()
                // Stopped and started again: the newer look again answers for the screen.
                guard recheckTasks[roomID]?.token == token else {
                    Self.discard(fresh)
                    return .cancelled(paid: true)
                }
                // Removed, or inspected afresh, while he was looking: this answer is about something else now.
                guard let current = book.room(roomID), current.stillMatches(asked: open.map(\.id)) else {
                    Self.discard(fresh)
                    return .overtaken(paid: true)
                }
                guard answer.sameScreen else {
                    Self.discard(fresh)
                    says = SnailLines.differentScreen
                    return .differentScreen
                }
                var ticked = 0
                var disproved = 0
                // The new picture and what he found, in one change.
                book.updateRoom(roomID) { room in
                    if let fresh {
                        room.imagePath = fresh.path
                        if let origin { room.web = origin }
                    }
                    ticked = room.apply(answer, asked: open.map(\.id))
                    // He has looked and it's still there: the agent's word no longer stands, the
                    // snag goes back on its list, and the agent is told when he saw it.
                    disproved = room.disproveClaims(among: open.map(\.id))
                    room.tidyNotes()
                    room.inspectedPrint = readPrint
                }
                // Gone after a fix: it was real enough for someone to change code for it. Kept with the
                // picture he raised it on (`current`), before that is cleared away: the new one is the
                // fixed screen and can't show the fault.
                if let after = book.room(roomID), !SampleScreen.isSample(after) {
                    let real = RulingStore.tickedOff(before: current, after: after, asked: open.map(\.id), job: jobName.isEmpty ? "New job" : jobName)
                    if !real.isEmpty { _ = try? rulings.record(real) }
                }
                if let fresh {
                    ImageCache.forget(oldPath)
                    if fresh.path != oldPath, Recheck.isOwnRecapture(oldPath) { try? FileManager.default.removeItem(atPath: oldPath) }
                }
                stillThere += disproved
                says = SnailLines.rechecked(fixed: ticked, left: book.room(roomID)?.openSnags.count ?? 0)
                reflectWatched()
                return .checked(ticked: ticked, disproved: disproved)
            } catch let failure as WebCapture.Failure {
                Self.discard(fresh)
                let where_ = webAddress.map { address in
                    guard let host = address.host else { return address.absoluteString }
                    return address.port.map { "\(host):\($0)" } ?? host
                } ?? "the page"
                let message = "Couldn't load \(where_) to look again. \(failure.localizedDescription) If your dev server isn't running, start it; to use a different address, choose Change local address on the job."
                problem = message
                return .failed(message, paid: false)
            } catch {
                Self.discard(fresh)
                // Stopped because the screen was removed: that is the screen going, not a stop.
                if book.room(roomID) == nil { return .overtaken(paid: asking) }
                guard let failure = CallProblem(error) else { return .cancelled(paid: asking) }
                problem = failure.message
                // Signed out, or out of usage: ask Claude Code again, so the sign-in card shows if it's that.
                if failure.stopsTheRest { checkSetup() }
                return .failed(failure.message, paid: asking)
            }
        }
        recheckTasks[roomID] = (token, task)
        return task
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
    /// Screens with a reported fix he can check: not one only on a snag the owner wrote in.
    private var claimedRooms: [Room] { round.rooms.filter { $0.state == .done && $0.snags.contains { $0.isClaimed && !$0.raisedByOwner } } }
    var claimedRoomCount: Int { claimedRooms.count }
    @Published private(set) var checkingClaims = false
    /// Reported fixes a look again found still there, counted across one "Check them".
    private var stillThere = 0

    /// Take the agent's word: every snag it reported fixed is ticked off, and kept as a real fault.
    func acceptClaims() {
        let claimed = round.rooms.flatMap { room in room.snags.filter(\.isClaimed).map { (room: room.id, snag: $0.id) } }
        guard !claimed.isEmpty else { return }
        decide(claimed, as: .fixed, action: "Accept All")
        says = SnailLines.accepted(claimed.count)
    }

    /// Open snags on this job an agent doubts are snags, waiting for the owner's ruling.
    var queriedCount: Int { round.rooms.reduce(0) { $0 + $1.snags.filter(\.isQueried).count } }

    /// Agree with every query on this job in one go: each is dismissed as not a snag, as if pressed.
    func agreeWithQueries() {
        let queried = round.rooms.flatMap { room in room.snags.filter(\.isQueried).map { (room: room.id, snag: $0.id) } }
        guard !queried.isEmpty else { return }
        decide(queried, as: .notASnag, action: "Agree with All")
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
            // Screens whose picture can't have changed are skipped, and nothing on them is withdrawn.
            var unchecked = 0, skipped = 0
            for room in rooms {
                switch await recheck(room.id).value {
                // A dev server that's down fails every screen the same way: stop at the first.
                case .failed, .cancelled: return
                case .unchanged: unchecked += 1
                case .differentScreen, .overtaken, .skipped: skipped += 1
                case .checked: continue
                }
            }
            guard unchecked == 0 else {
                says = SnailLines.claimsUnchecked(unchecked, stillThere: stillThere)
                notice = unchecked == 1
                    ? "1 screen wasn't checked: its picture hasn't changed since he looked. Save a new screenshot over it, or add the new one, then check again."
                    : "\(unchecked) screens weren't checked: their pictures haven't changed since he looked. Save new screenshots over them, or add the new ones, then check again."
                return
            }
            guard skipped == 0 else {
                says = SnailLines.claimsSkipped(skipped, of: rooms.count, stillThere: stillThere)
                return
            }
            says = stillThere == 0 ? SnailLines.claimsHeld : SnailLines.claimsLeft(stillThere)
        }
    }

    /// Web captures running from the capture sheet. An update waits while there are any.
    private(set) var webCapturesRunning = 0
    func webCaptureStarted() { webCapturesRunning += 1 }
    func webCaptureEnded() { webCapturesRunning = max(0, webCapturesRunning - 1) }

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
        // With the job: its name heads the list and its house rules go with it.
        var own = job
        own.round = ownRound
        NSPasteboard.general.setString(JobSheet.markdown(for: own), forType: .string)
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
            let command = try Handoff.prepare(round: ownRound, job: job.name.isEmpty ? nil : job.name, houseRules: job.houseRules,
                                              projectFolder: folder, claude: ClaudeCLI.locate())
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
        alert.messageText = "Delete the job \"\(job.displayName)\"?"
        alert.informativeText = "This takes its \(round.rooms.count == 1 ? "screen" : "\(round.rooms.count) screens") and snag list off Snag. The screenshots stay where they are, and your \"not a snag\" decisions are kept."
        alert.addButton(withTitle: "Delete job")
        alert.addButton(withTitle: "Cancel")
        alert.buttons.first?.hasDestructiveAction = true
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        clearMessages()
        if watchJob == id { watcher.stop() }
        let ids = round.rooms.map(\.id)
        let wasInspecting = cancelInspections(ids)
        stopRechecks(ids)
        for room in round.rooms { ImageCache.forget(room.imagePath) }
        book.remove(id)
        undoManager.removeAllActions(withTarget: self)
        if wasInspecting { inspect() }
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
        round.signOff(at: Date())
        says = SnailLines.signedOff
    }

    /// True when Sign Off would do something.
    var canSignOff: Bool { round.canSignOff && !signedOff }

    /// The open job's sign-off while it stands: when, and the counts at that moment.
    var signOffRecord: SignOff? { round.standingSignOff }

    // MARK: Snags the owner raises

    /// True while the add-a-snag form is open. Set by the view, and by Snags › Add a Snag… (the view
    /// opens the form when it turns true). Counts as a sheet, so rulings and arrows stand aside.
    @Published var addingSnag = false

    /// Snags › Add a Snag…: ask the view for the form, on the selected screen.
    func startAddingSnag() {
        guard canAddSnag, !sheetIsUp else { return }
        clearMessages()
        addingSnag = true
    }

    /// The selected screen can take a snag the owner writes in: any screen but his sample.
    var canAddSnag: Bool {
        guard let room else { return false }
        return !SampleScreen.isSample(room)
    }

    /// Put a snag the owner saw on a screen, because he missed it. `point` is where they pointed, as
    /// fractions of the screenshot's width and height from its top-left (nil: the whole screen). It
    /// is open and counted like his own, marked as the owner's, never sent back to him, and kept for
    /// the scorecard as one he missed. Any sign-off goes. Undoable (Add Snag). Returns its id, or nil
    /// when nothing was added (no title, the screen has gone, or it is his sample).
    @discardableResult
    func addSnag(to roomID: Room.ID, title: String, detail: String = "", severity: Severity = .minor,
                 at point: CGPoint? = nil) -> Snag.ID? {
        guard let jobID = book.jobID(forRoom: roomID), let room = book.room(roomID), !SampleScreen.isSample(room),
              let snag = OwnerSnag.make(title: title, detail: detail, severity: severity,
                                        at: point.map { (Double($0.x), Double($0.y)) }) else { return nil }
        clearMessages()
        let signOffBefore = book.job(jobID)?.round.signOff
        let wasSigned = book.job(jobID)?.round.isSignedOff ?? false
        guard raise(snag, on: roomID, in: jobID) else { return nil }
        says = wasSigned ? Self.signOffGone : SnailLines.missedNoted
        registerAddSnag(snag, on: roomID, in: jobID, signOffBefore: signOffBefore, manager: undoManager)
        return snag.id
    }

    /// Put it on its screen and keep it for the scorecard. False when the screen has gone.
    private func raise(_ snag: Snag, on roomID: Room.ID, in jobID: Job.ID) -> Bool {
        var changed = book
        var raised = false
        changed.updateRound(of: jobID) { raised = $0.raise(snag, on: roomID) }
        guard raised, let room = changed.room(roomID) else { return false }
        book = changed
        // The scorecard's only kind of case that can show a change finding more. Fails quietly, as
        // its other records do: the snag is on the list either way.
        try? rulings.record(snag, on: room, job: book.job(jobID)?.displayName ?? Job.unnamed, verdict: .missed, by: .owner)
        if jobID == book.openID {
            selectedRoom = roomID
            selectedSnag = snag.id
        }
        reflectWatched()
        updateLine()
        return true
    }

    /// Undo for Add Snag takes it off again and puts back the sign-off it cleared; redo adds it again.
    private func registerAddSnag(_ snag: Snag, on roomID: Room.ID, in jobID: Job.ID, signOffBefore: SignOff?, manager: UndoManager) {
        manager.registerUndo(withTarget: self) { model in
            var changed = model.book
            var taken: Snag?
            changed.updateRound(of: jobID) { taken = $0.withdraw(snag.id) }
            guard taken != nil else { return }
            changed.setSignOff(signOffBefore, for: jobID)
            model.clearMessages()
            model.book = changed
            model.rulings.forget(snag.id)
            if model.selectedSnag == snag.id { model.selectedSnag = nil }
            model.reflectWatched()
            model.updateLine()
            manager.registerUndo(withTarget: model) { model in
                model.clearMessages()
                guard model.raise(snag, on: roomID, in: jobID) else { return }
                model.registerAddSnag(snag, on: roomID, in: jobID, signOffBefore: signOffBefore, manager: manager)
            }
            manager.setActionName("Add Snag")
        }
        manager.setActionName("Add Snag")
    }

    /// What he says when something the owner did takes a sign-off away.
    static let signOffGone = "That's the sign-off gone."

    /// Look Again found only snags the owner wrote in open on the screen.
    static let ownerSnagsOnly = "He only looks again at snags he raised. Mark the ones you raised yourself."

    /// What an agent is told when it reported fixed a snag the owner wrote in.
    static func ownerClaimsNote(_ count: Int) -> String {
        count == 1
            ? "1 snag reported fixed was raised by the owner, not the inspector, so he doesn't check it. The owner checks it in Snag."
            : "\(count) snags reported fixed were raised by the owner, not the inspector, so he doesn't check them. The owner checks those in Snag."
    }

    // MARK: Exporting a report

    /// File › Export Report… has something to show: an inspected screen that isn't his sample.
    var canExportReport: Bool { ownRound.inspectedCount > 0 }

    /// Ask where to save the open job's report, then write it there and nowhere else. The pictures are
    /// made off the main thread.
    func exportReport() {
        guard canExportReport else { return }
        clearMessages()
        var reportJob = job
        reportJob.round = ownRound
        let now = Date()
        let panel = NSSavePanel()
        panel.title = "Export Report"
        panel.prompt = "Export"
        panel.message = "One HTML file with the screenshots in it, to open in any browser."
        panel.nameFieldStringValue = JobReport.fileName(for: reportJob, at: now)
        panel.allowedContentTypes = [.html]
        panel.canCreateDirectories = true
        panel.isExtensionHidden = false
        guard panel.runModal() == .OK, let file = panel.url else { return }
        Task {
            let failure = await Task.detached { () -> String? in
                do {
                    try JobReport.write(JobReport.html(for: reportJob, at: now), to: file)
                    return nil
                } catch {
                    return error.localizedDescription
                }
            }.value
            if let failure {
                problem = "Couldn't save the report: \(failure)"
            } else {
                notice = "Saved the report as \(file.lastPathComponent)."
                NSWorkspace.shared.activateFileViewerSelecting([file])
            }
        }
    }

    // MARK: The Dock

    /// The number of snags waiting on the owner's word, on every job: reported fixed or queried by an
    /// agent. Nothing at zero. No notifications.
    private func updateBadge() {
        let count = book.waitingOnOwner
        NSApp?.dockTile.badgeLabel = count > 0 ? "\(count)" : nil
    }

    // MARK: Sheets the menus open

    /// Set to show the window picker (File › Watch a Window…). The window's sheet binds to it.
    @Published var pickingWindow = false
    /// Set to show the web capture sheet (File › Inspect a Web Page…). The window's sheet binds to it.
    @Published var capturingWeb = false

    func watchAWindow() { clearMessages(); pickingWindow = true }
    func inspectAWebPage() { clearMessages(); capturingWeb = true }

    /// A sheet is up: the menu's single-key rulings and arrows stand aside for its text fields.
    var sheetIsUp: Bool { pickingWindow || capturingWeb || editingHouseRules || addingSnag }

    // MARK: Moving about with the keyboard

    /// The selected snag, if it's on the selected screen.
    var selected: (room: Room, snag: Snag)? {
        guard let room, let id = selectedSnag, let snag = room.snags.first(where: { $0.id == id }) else { return nil }
        return (room, snag)
    }

    private func select(_ pick: (room: Room.ID, snag: Snag.ID)?) {
        guard let pick else { return }
        selectedRoom = pick.room
        selectedSnag = pick.snag
    }

    /// The next open snag on this screen, then on the next screen with any, round to the start.
    func selectNextSnag() { select(round.neighbourSnag(of: selectedRoom.map { ($0, selectedSnag) }, forward: true)) }
    func selectPreviousSnag() { select(round.neighbourSnag(of: selectedRoom.map { ($0, selectedSnag) }, forward: false)) }

    func selectNextScreen() {
        guard let next = round.neighbourRoom(of: selectedRoom, forward: true) else { return }
        selectedRoom = next
        selectedSnag = nil
    }

    func selectPreviousScreen() {
        guard let next = round.neighbourRoom(of: selectedRoom, forward: false) else { return }
        selectedRoom = next
        selectedSnag = nil
    }

    var canMoveBetweenScreens: Bool { round.rooms.count > 1 || (round.rooms.count == 1 && selectedRoom != round.rooms.first?.id) }

    // MARK: Rulings on the selected snag (the Snags menu)

    var canMarkSelectedFixed: Bool { selected.map { $0.snag.status != .fixed } ?? false }
    var canDismissSelected: Bool { selected.map { $0.snag.status == .open } ?? false }
    /// Reopen a fixed snag, put back a dismissed one, or "Still a snag" on a queried one.
    var canReopenSelected: Bool { selected.map { $0.snag.status != .open || $0.snag.isQueried } ?? false }

    func markSelectedFixed() {
        guard let (room, snag) = selected, canMarkSelectedFixed else { return }
        mark(snag.id, in: room.id, as: .fixed)
    }

    func dismissSelected() {
        guard let (room, snag) = selected, canDismissSelected else { return }
        mark(snag.id, in: room.id, as: .notASnag)
    }

    func reopenSelected() {
        guard let (room, snag) = selected, canReopenSelected else { return }
        if snag.status == .notASnag { putBack(snag) } else { mark(snag.id, in: room.id, as: .open) }
    }

    /// Look Again would start on the selected screen.
    var canLookAgain: Bool {
        guard let room, room.state == .done, !SampleScreen.isSample(room), !room.checkableSnags.isEmpty else { return false }
        return !rechecking.contains(room.id)
    }

    func lookAgainAtSelected() {
        guard canLookAgain, let room else { return }
        recheck(room.id)
    }

    // MARK: Menu state

    var canCopySnagList: Bool { ownRound.openCount > 0 }
    var canRetryFailed: Bool { round.failedCount > 0 }
    var canStartNewJob: Bool { !job.isBlank }
    /// The hand-over's name, as the menu and the button give it.
    var handOverTitle: String { Preferences.handOverInTerminal ? "Hand to Claude Code" : "Hand to Your Agent" }

    // MARK: Signing out of sites

    /// File › Sign Out of All Sites: asks first, then signs out of every site.
    func signOutOfEverySite() {
        Task {
            guard await WebSession.askThenForget() else { return }
            says = SnailLines.signedOutEverywhere
        }
    }

    // MARK: Saving

    /// Shown for as long as it holds, not cleared by the next action: why nothing is being saved.
    var readOnlyBanner: String? {
        switch readOnly {
        case .newer: return "These jobs were saved by a newer Snag, so nothing you do here is kept and he won't inspect. Update Snag to work on them."
        case .cantKeepAside: return "Snag couldn't read its jobs file safely, so changes aren't saved. Quit Snag and check its folder in Application Support."
        case nil: return saveProblem
        }
    }

    /// The last save that failed, until one works. Shown with `readOnlyBanner`.
    @Published private(set) var saveProblem: String?
}

/// His lines for what this pass added. Kept here beside what says them.
extension SnailLines {
    static func stopped(_ held: Int) -> String { "Stopped. \(held) not looked at." }
    static let notNow = "Right you are. Nothing sent."
    static func claimsSkipped(_ skipped: Int, of total: Int, stillThere: Int) -> String {
        "Checked \(total - skipped) of \(total). \(skipped) I couldn't check." + (stillThere > 0 ? " \(stillThere) still there." : "")
    }
    static let putBack = "Back on the list. I'll raise it again."
    static let signedOutEverywhere = "Signed out of every site."
    static func claimsUnchecked(_ unchecked: Int, stillThere: Int) -> String {
        "Couldn't check \(unchecked): same pictures as before." + (stillThere > 0 ? " \(stillThere) still there." : "")
    }
}

/// Watches a folder for files arriving, and keeps watching if the folder is deleted or renamed while
/// Snag is open: it is made again and watched afresh.
@MainActor
final class FolderWatch {
    let folder: URL
    private let onChange: () -> Void
    private var source: DispatchSourceFileSystemObject?

    init(folder: URL, onChange: @escaping () -> Void) {
        self.folder = folder
        self.onChange = onChange
        arm()
    }

    deinit { source?.cancel() }

    private func arm() {
        source?.cancel()
        source = nil
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let descriptor = open(folder.path, O_EVTONLY)
        guard descriptor >= 0 else {
            // Couldn't be made just now: try again shortly.
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in
                MainActor.assumeIsolated { self?.arm() }
            }
            return
        }
        let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: descriptor, eventMask: [.write, .delete, .rename, .revoke], queue: .main)
        source.setEventHandler { [weak self] in
            MainActor.assumeIsolated {
                guard let self, let source = self.source else { return }
                // The folder itself went (deleted, renamed, its drive gone): watch a new one where it was.
                if !source.data.isDisjoint(with: [.delete, .rename, .revoke]) { self.arm() }
                self.onChange()
            }
        }
        source.setCancelHandler { close(descriptor) }
        source.resume()
        self.source = source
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
