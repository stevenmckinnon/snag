import AppKit
import Combine
import SnagCore

/// Follows one window while the owner uses it. By default it only keeps the snail on the window and
/// takes a picture when asked (`snap()`). With `automatic` on, it also looks at the window twice a
/// second and takes a picture each time a new screen settles, which costs the watched app some speed.
@MainActor
final class Watcher: ObservableObject {
    /// What the perch shows.
    enum State: Equatable {
        case watching
        /// An inspection is running.
        case looking
        /// Open snags across the session so far.
        case found(count: Int, major: Bool)
        /// The last inspection found nothing. Goes back to `watching` after a moment.
        case clean
        case paused(String)
    }

    /// Where the watched window is, for the perch: its frame and the frames of the windows in front
    /// of it, all in AppKit screen coordinates.
    struct Sighting: Equatable {
        var frame: CGRect
        var inFront: [CGRect]
    }

    @Published private(set) var window: WindowList.Entry?
    /// False while the window is minimised, hidden, on another Space or gone. Nothing is captured then.
    @Published private(set) var onScreen = false
    @Published private(set) var state: State = .watching
    /// True while paused in a way the owner can carry on from (the screen limit, a failed save, no
    /// permission). Pauses that clear by themselves, like the window being minimised, aren't.
    @Published private(set) var canCarryOn = false
    /// New screens saved this session.
    @Published private(set) var screenCount = 0
    /// Why watching ended, when it ended by itself ("The window was closed.").
    @Published private(set) var stopReason: String?

    /// The watched window's frame in AppKit screen coordinates. Not published: it changes up to 60
    /// times a second while the window is dragged, and the main window doesn't need to redraw for it.
    private(set) var bounds: CGRect?
    /// For the perch. Nil when there's nothing for him to sit on.
    let sightings = CurrentValueSubject<Sighting?, Never>(nil)

    /// A new screen settled; the PNG is at this URL.
    var onNewScreen: ((URL) -> Void)?
    /// Back on a screen already saved this session. The index counts from 0, in the order saved.
    var onRevisit: ((Int) -> Void)?
    /// Watching ended. The reason is nil when `stop()` was called.
    var onStop: ((String?) -> Void)?
    /// Names already on the walk-round, so a new picture never shares one.
    var takenNames: () -> Set<String> = { [] }

    /// Look at the window all the time and inspect each new screen without being asked. Read at `start`.
    var automatic = false
    /// True while a picture the owner asked for is being taken.
    @Published private(set) var snapping = false
    /// A picture the owner asked for couldn't be taken, and why.
    var onSnapFailed: ((String) -> Void)?

    /// New screens allowed before he pauses, so a busy app can't run up a bill unattended.
    var screenLimit = 40
    /// Seconds between looks at the window.
    var pollInterval: TimeInterval = 0.5
    var settings = ChangeDetector.Settings()
    /// Where each session's folder of pictures goes. Dev runs and tests point this at a temporary folder.
    var captureRoot: URL = AppFolders.captures

    /// The folder this session's pictures go in. Made when the first one is saved.
    private(set) var folder: URL?

    /// The pictures compared to spot a change are this small; only a new screen is taken at full size.
    private static let lookSize = 320

    private var detector = ChangeDetector()
    private var presence = WindowPresence()
    private var tracking: Timer?
    private var polling: Task<Void, Never>?
    /// Bumped on every start and stop, so work begun for one session can tell it has been overtaken.
    private var session = 0
    /// The watched window's frame in the window server's coordinates, for the capture.
    private var serverFrame: CGRect?
    /// What the perch would show if nothing were paused.
    private var underneath: State = .watching
    /// A pause the owner has to carry on from.
    private var pause: String?
    /// A pause that clears by itself when the window is back on screen.
    private var away: String?
    private var cleanTimer: Task<Void, Never>?
    /// Screens saved since the owner last said to carry on.
    private var screensSinceResume = 0
    /// The detector's screen numbers, mapped to the order they were saved in (what `onRevisit` reports).
    /// A screen the detector noted but that couldn't be saved has no entry, and is saved when next seen.
    private var saved: [Int: Int] = [:]
    /// The detector's number for the screen last reported (saved or revisited), so coming back to it
    /// after a gap in watching doesn't report it again.
    private var shown: Int?
    /// The window has gone; waiting a moment to see whether its app is quitting too.
    private var ending: Task<Void, Never>?
    /// Numbers for pictures the owner asked for, kept apart from the detector's own.
    private var askedFor = 0
    /// When the window last moved, or a drag began: he follows a moving window at full speed and
    /// checks on a still one a few times a second.
    private var movedAt: TimeInterval = 0
    /// How often the tracking timer fires now (`Pace`).
    private var pace: TimeInterval = 0
    /// Sees a drag start anywhere, so the perch speeds up at once rather than a moment late.
    private var dragMonitor: Any?

    /// How often he checks where the window is.
    private enum Pace {
        /// While it is moving: every frame, so the perch keeps up with a drag.
        static let moving: TimeInterval = 1.0 / 60
        /// Still, and on screen.
        static let still: TimeInterval = 0.25
        /// Minimised, hidden or on another Space: only enough to notice it come back.
        static let away: TimeInterval = 1
        /// How long after the last movement it counts as moving.
        static let settle: TimeInterval = 0.6
    }

    var isWatching: Bool { window != nil }

    /// Paused because macOS won't let Snag record the screen. Settings is the way out, then a reopen.
    var pausedForPermission: Bool { pause == WindowCapture.Failure.noPermission.localizedDescription }

    // MARK: Starting and stopping

    func start(window entry: WindowList.Entry) {
        stop()
        session += 1
        stopReason = nil
        window = entry
        screenCount = 0
        screensSinceResume = 0
        saved = [:]
        shown = nil
        detector = ChangeDetector(settings: settings)
        presence = WindowPresence()
        underneath = .watching
        pause = nil
        away = nil

        let stamp = ISO8601DateFormatter().string(from: Date()).replacingOccurrences(of: ":", with: "-")
        folder = WindowRules.sessionFolder(in: captureRoot, stamp: stamp) { FileManager.default.fileExists(atPath: $0.path) }

        // Asking shows the system prompt the first time and does nothing after that.
        if !WindowCapture.hasPermission, !WindowCapture.askForPermission() {
            pause = WindowCapture.Failure.noPermission.localizedDescription
        }
        publishState()
        track()

        // A still window is checked a few times a second, so following it costs next to nothing; a
        // drag anywhere speeds that up to every frame until the window settles.
        pace = 0
        setPace(Pace.still)
        dragMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDragged]) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.isWatching, self.onScreen else { return }
                self.movedAt = ProcessInfo.processInfo.systemUptime
                self.setPace(Pace.moving)
            }
        }

        guard automatic else { return }
        let session = self.session
        polling = Task { [weak self] in
            while !Task.isCancelled {
                guard let watcher = self else { return }
                await watcher.look(session)
                let interval = watcher.pollInterval
                try? await Task.sleep(for: .seconds(interval))
            }
        }
    }

    /// The owner asked for the screen that's up right now: take it at full size and hand it over.
    func snap() {
        guard let window, !snapping else { return }
        if !WindowCapture.hasPermission {
            pause = WindowCapture.Failure.noPermission.localizedDescription
            publishState()
            return
        }
        guard onScreen, serverFrame != nil else {
            onSnapFailed?("He can't see \(window.app)'s window just now. Bring it back on screen and click him again.")
            return
        }
        snapping = true
        askedFor -= 1
        let index = askedFor, session = self.session
        Task { [weak self] in
            await self?.save(index, of: window, session: session, askedFor: true)
            self?.snapping = false
        }
    }

    func stop() {
        end(because: nil)
    }

    /// Carry on after a pause: once the permission is granted, or for another `screenLimit` screens.
    func resume() {
        guard isWatching, pause != nil else { return }
        if !WindowCapture.hasPermission {
            pause = WindowCapture.Failure.noPermission.localizedDescription
        } else {
            pause = nil
            screensSinceResume = 0
            detector.interrupt()
        }
        publishState()
    }

    private func end(because reason: String?) {
        guard isWatching else { return }
        session += 1
        tracking?.invalidate(); tracking = nil
        pace = 0
        if let dragMonitor { NSEvent.removeMonitor(dragMonitor); self.dragMonitor = nil }
        polling?.cancel(); polling = nil
        cleanTimer?.cancel(); cleanTimer = nil
        ending?.cancel(); ending = nil
        window = nil
        bounds = nil
        serverFrame = nil
        if sightings.value != nil { sightings.send(nil) }
        onScreen = false
        pause = nil
        away = nil
        underneath = .watching
        publishState()
        stopReason = reason
        onStop?(reason)
    }

    // MARK: What the perch shows

    func markLooking() {
        show(.looking)
    }

    /// An inspection finished. `open` is the number of open snags across the session.
    func markResult(open: Int, major: Bool) {
        if open > 0 {
            show(.found(count: open, major: major))
        } else {
            show(.clean)
            // Long enough to notice the tick, then back to plain watching.
            cleanTimer = Task { [weak self] in
                try? await Task.sleep(for: .seconds(2.5))
                guard !Task.isCancelled, self?.underneath == .clean else { return }
                self?.show(.watching)
            }
        }
    }

    private func show(_ new: State) {
        cleanTimer?.cancel()
        underneath = new
        publishState()
    }

    private func publishState() {
        let shown = (pause ?? away).map(State.paused) ?? underneath
        if state != shown { state = shown }
        let resumable = isWatching && pause != nil
        if canCarryOn != resumable { canCarryOn = resumable }
    }

    // MARK: Following the window

    /// One tick of the tracking timer: where is the window, and how soon to look again.
    private func tick() {
        track()
        guard isWatching else { return }
        let moving = ProcessInfo.processInfo.systemUptime - movedAt < Pace.settle
        setPace(!onScreen && away != nil ? Pace.away : moving ? Pace.moving : Pace.still)
    }

    private func setPace(_ interval: TimeInterval) {
        guard interval != pace || tracking == nil else { return }
        tracking?.invalidate()
        pace = interval
        let timer = Timer(timeInterval: interval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        // Following a drag must be on time; otherwise macOS may group the wake-ups with others.
        timer.tolerance = interval == Pace.moving ? 0 : interval * 0.2
        RunLoop.main.add(timer, forMode: .common)
        tracking = timer
    }

    private func track() {
        guard let window else { return }
        let whereabouts = WindowList.whereabouts(of: window.id)
        let sighting: WindowPresence.Sighting
        switch whereabouts {
        case .onScreen: sighting = .onScreen
        case .hidden: sighting = .hidden
        case .closed: sighting = .missing
        }

        switch presence.note(sighting, at: ProcessInfo.processInfo.systemUptime) {
        case .gone:
            lostSight()
            guard WindowList.isRunning(window.pid) else {
                end(because: WindowRules.goneReason(app: window.app, appStillRunning: false))
                return
            }
            // The app may still be shutting down: its windows go first. Look again in a second
            // before saying the window was closed.
            guard ending == nil else { return }
            let session = self.session
            ending = Task { [weak self] in
                try? await Task.sleep(for: .seconds(1))
                guard let self, !Task.isCancelled, session == self.session, let window = self.window else { return }
                self.ending = nil
                self.end(because: WindowRules.goneReason(app: window.app, appStillRunning: WindowList.isRunning(window.pid)))
            }
        case .checking:
            // Out of the listing for a moment. Hide him and hold off capturing until it's clear either way.
            lostSight()
        case .hidden(let longEnough):
            lostSight()
            setAway(longEnough ? WindowRules.awayReason : nil)
        case .onScreen:
            ending?.cancel(); ending = nil
            guard case .onScreen(let frame) = whereabouts else { return }
            if serverFrame != frame { movedAt = ProcessInfo.processInfo.systemUptime }
            serverFrame = frame
            let flipped = frame.flippedToAppKit
            bounds = flipped
            if !onScreen { onScreen = true }
            setAway(nil)
            let seen = Sighting(frame: flipped, inFront: WindowList.inFront(of: window.id).map(\.flippedToAppKit))
            if sightings.value != seen { sightings.send(seen) }
        }
    }

    private func lostSight() {
        if sightings.value != nil { sightings.send(nil) }
        if onScreen {
            onScreen = false
            // What he saw before it went away says nothing about how long it's been still since.
            detector.interrupt()
        }
    }

    private func setAway(_ reason: String?) {
        guard away != reason else { return }
        away = reason
        publishState()
    }

    // MARK: Looking

    private func look(_ session: Int) async {
        guard session == self.session, let window, onScreen, pause == nil, away == nil, let serverFrame else { return }
        let time = ProcessInfo.processInfo.systemUptime
        let print: Fingerprint
        do {
            print = try await Self.fingerprint(of: window.id, frame: serverFrame)
        } catch WindowCapture.Failure.noPermission {
            guard session == self.session else { return }
            pause = WindowCapture.Failure.noPermission.localizedDescription
            publishState()
            return
        } catch {
            // The window moved Space or closed mid-look, or the capture hiccuped. Tracking deals with
            // the first two; for the third, the next look is half a second away.
            return
        }
        // Stopped, restarted, paused or out of sight while the picture was being taken.
        guard session == self.session, onScreen, pause == nil, away == nil else { return }

        switch detector.feed(print, at: time) {
        case .newScreen(let index):
            await save(index, of: window, session: session)
        case .seenBefore(let index):
            if let order = saved[index] {
                if shown != index { onRevisit?(order) }
                shown = index
            } else {
                // Noted last time but never saved: save it now, so it still gets inspected, once.
                await save(index, of: window, session: session)
            }
        case nil:
            break
        }
    }

    /// Off the main thread: a small capture, shrunk to a fingerprint.
    private nonisolated static func fingerprint(of id: CGWindowID, frame: CGRect) async throws -> Fingerprint {
        let image = try await WindowCapture.capture(windowID: id, frame: frame, longestSide: lookSize)
        guard let print = Fingerprint(image: image) else { throw WindowCapture.Failure.failed("The picture came back empty.") }
        return print
    }

    /// Takes the screen at full size and writes it out. `index` is the detector's number for it.
    private func save(_ index: Int, of window: WindowList.Entry, session: Int, askedFor: Bool = false) async {
        guard let folder, saved[index] == nil else { return }
        let file = folder.appendingPathComponent(WindowRules.screenName(app: window.app, number: screenCount + 1, taken: takenNames()) + ".png")
        let frame = serverFrame
        do {
            try await Task.detached {
                let image = try await WindowCapture.capture(windowID: window.id, frame: frame)
                try WindowCapture.writePNG(image, to: file)
            }.value
        } catch WindowCapture.Failure.noPermission {
            guard session == self.session else { return }
            pause = WindowCapture.Failure.noPermission.localizedDescription
            publishState()
            return
        } catch WindowCapture.Failure.windowGone {
            // It went off screen just then. It'll be saved when it's seen again.
            if askedFor { onSnapFailed?("The window went off screen before he could take it. Click him again.") }
            return
        } catch {
            guard session == self.session else { return }
            if askedFor {
                onSnapFailed?("Couldn't take that screen: \(error.localizedDescription)")
            } else {
                pause = error.localizedDescription
                publishState()
            }
            return
        }
        guard session == self.session else { return }
        saved[index] = screenCount
        shown = index
        screenCount += 1
        screensSinceResume += 1
        onNewScreen?(file)
        // A screen the owner asked for is never a surprise, so it doesn't count towards the pause.
        guard !askedFor else { return }
        let limit = max(1, screenLimit)
        if screensSinceResume >= limit {
            pause = "Paused after \(limit) new screens, so nothing runs up a bill unattended. Carry on from Snag."
            publishState()
        }
    }
}
