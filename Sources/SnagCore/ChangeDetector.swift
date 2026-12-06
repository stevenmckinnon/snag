import CoreGraphics
import Foundation

/// A frame boiled down to a small greyscale grid: enough to tell two screens apart, cheap to compare.
public struct Fingerprint: Equatable, Sendable {
    public static let defaultSide = 32

    public var side: Int
    /// `side * side` brightness values, row by row from the top.
    public var cells: [UInt8]

    public init(side: Int = Fingerprint.defaultSide, cells: [UInt8]) {
        precondition(cells.count == side * side, "a fingerprint is a square grid")
        self.side = side
        self.cells = cells
    }

    /// Shrinks the frame onto the grid. Nil only if the image can't be drawn.
    public init?(image: CGImage, side: Int = Fingerprint.defaultSide) {
        var cells = [UInt8](repeating: 0, count: side * side)
        let drawn = cells.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(data: buffer.baseAddress, width: side, height: side, bitsPerComponent: 8,
                                          bytesPerRow: side, space: CGColorSpaceCreateDeviceGray(),
                                          bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return false }
            // High quality averages each cell's pixels; cheaper settings sample a few and flicker.
            context.interpolationQuality = .high
            context.draw(image, in: CGRect(x: 0, y: 0, width: side, height: side))
            return true
        }
        guard drawn else { return nil }
        self.init(side: side, cells: cells)
    }

    /// Mean absolute difference, 0 (identical) to 1 (black against white).
    public func distance(to other: Fingerprint) -> Double {
        distance(to: other, ignoring: nil)
    }

    /// The same, over the cells not marked in `ignoring` (one flag per cell). 1 when nothing is left to compare.
    public func distance(to other: Fingerprint, ignoring: [Bool]?) -> Double {
        guard side == other.side, !cells.isEmpty else { return 1 }
        let ignoring = ignoring?.count == cells.count ? ignoring : nil
        var total = 0, counted = 0
        for index in cells.indices where ignoring?[index] != true {
            total += abs(Int(cells[index]) - Int(other.cells[index]))
            counted += 1
        }
        guard counted > 0 else { return 1 }
        return Double(total) / Double(counted) / 255
    }
}

/// Watches fingerprints go by and says when a new screen has appeared and stopped moving.
public struct ChangeDetector: Sendable {
    public struct Settings: Equatable, Sendable {
        /// Further than this from the screen we last settled on, and it's a different screen.
        /// A new page moves about 0.05 or more; a ticking clock or blinking cursor under 0.003.
        public var changeThreshold: Double
        /// Frames closer together than this count as standing still.
        public var settleThreshold: Double
        /// How long it has to stand still, in seconds, so animation and scrolling don't each count.
        public var quietPeriod: TimeInterval
        /// Closer than this to a screen settled on earlier, and it's that screen again.
        public var seenThreshold: Double

        /// A cell that keeps changing frame after frame (a video, a carousel, a looping animation) is left
        /// out when judging whether the screen has stopped moving, as long as no more than this share
        /// of the screen is restless. More than that and it's the whole screen moving (scrolling, a
        /// full-window video), which has to stop before it counts.
        public var restlessShare: Double

        public init(changeThreshold: Double = 0.02, settleThreshold: Double = 0.006,
                    quietPeriod: TimeInterval = 1.2, seenThreshold: Double = 0.02, restlessShare: Double = 0.4) {
            self.changeThreshold = changeThreshold
            self.settleThreshold = settleThreshold
            self.quietPeriod = quietPeriod
            self.seenThreshold = seenThreshold
            self.restlessShare = restlessShare
        }
    }

    public enum Event: Equatable, Sendable {
        /// A screen not seen this session. `index` counts settled screens from 0.
        case newScreen(index: Int)
        /// Back on a screen settled on earlier.
        case seenBefore(index: Int)
    }

    public var settings: Settings
    /// Every screen settled on this session, in the order first seen.
    public private(set) var screens: [Fingerprint] = []
    /// The screen we're on, as an index into `screens`.
    public private(set) var current: Int?

    /// The frame the quiet period is measured from, and when it arrived.
    private var still: (frame: Fingerprint, since: TimeInterval)?
    /// The frame before this one, for telling which cells keep changing.
    private var previous: Fingerprint?
    /// Per cell: how busy it has been lately. Each frame it changed adds 1; every frame it decays.
    private var activity: [Double] = []
    /// Per cell: changing so steadily that it's animation, not navigation.
    public private(set) var restless: [Bool] = []

    /// A cell has changed when it moves by more than this (out of 255). Rendering is exact, so real
    /// noise is 0; this is for the odd anti-aliasing shimmer.
    static let cellNoise = 6
    static let decay = 0.95
    /// Twenty changing frames in a row (ten seconds at the Watcher's half-second polling) make a cell
    /// restless; nineteen don't. Only videos and looping animations run that long. A loading spinner or
    /// skeleton shimmer that gives way to content within ten seconds never does, so the loading state
    /// is never taken for a settled screen and inspected as well as the content. It calms down after
    /// about seven to twelve quiet seconds.
    static let restlessFrom = 12.6
    static let calmBelow = 6.0

    public init(settings: Settings = Settings()) {
        self.settings = settings
    }

    /// Feed one frame. `time` is any steadily rising clock, in seconds.
    public mutating func feed(_ frame: Fingerprint, at time: TimeInterval) -> Event? {
        noteMovement(frame)
        guard let still else {
            self.still = (frame, time)
            return nil
        }
        // Measured against the first still frame, not the previous one, so a slow fade can't creep past.
        // If that fails, try again leaving out the restless cells: a playing video on an otherwise still
        // screen shouldn't stop the screen ever counting as settled.
        var ignoring: [Bool]?
        if frame.distance(to: still.frame) > settings.settleThreshold {
            guard let mask = usableRestlessMask,
                  frame.distance(to: still.frame, ignoring: mask) <= settings.settleThreshold else {
                self.still = (frame, time)
                return nil
            }
            ignoring = mask
        }
        guard time - still.since >= settings.quietPeriod else { return nil }

        if let current, frame.distance(to: screens[current], ignoring: ignoring) <= settings.changeThreshold { return nil }

        let nearest = screens.indices
            .map { (index: $0, distance: frame.distance(to: screens[$0], ignoring: ignoring)) }
            .min { $0.distance < $1.distance }
        if let nearest, nearest.distance <= settings.seenThreshold {
            current = nearest.index
            return .seenBefore(index: nearest.index)
        }
        screens.append(frame)
        current = screens.count - 1
        return .newScreen(index: screens.count - 1)
    }

    /// Forget the frame in hand, so the next one starts a fresh quiet period (after a gap in watching).
    /// Which screen we're on is forgotten too: coming back to the same one says `.seenBefore`, so a
    /// screen that was noted but couldn't be saved gets another chance.
    public mutating func interrupt() {
        current = nil
        still = nil
        previous = nil
        activity = []
        restless = []
    }

    /// The restless cells, if there are some and they're few enough to leave out.
    private var usableRestlessMask: [Bool]? {
        let count = restless.lazy.filter { $0 }.count
        guard count > 0, Double(count) <= settings.restlessShare * Double(restless.count) else { return nil }
        return restless
    }

    private mutating func noteMovement(_ frame: Fingerprint) {
        defer { previous = frame }
        guard let previous, previous.side == frame.side else {
            activity = Array(repeating: 0, count: frame.cells.count)
            restless = Array(repeating: false, count: frame.cells.count)
            return
        }
        for index in frame.cells.indices {
            let changed = abs(Int(frame.cells[index]) - Int(previous.cells[index])) > Self.cellNoise
            activity[index] = activity[index] * Self.decay + (changed ? 1 : 0)
            if activity[index] >= Self.restlessFrom {
                restless[index] = true
            } else if activity[index] < Self.calmBelow {
                restless[index] = false
            }
        }
    }
}

// MARK: - Following a window

/// Turns what the window server says about the watched window, moment to moment, into what to do.
/// A window that drops out of the listing for an instant isn't treated as closed, and a window
/// that's only out of sight for a moment (a Space switch going past) doesn't put up a message.
public struct WindowPresence: Sendable {
    public enum Sighting: Sendable {
        case onScreen
        /// Listed, but not on screen: minimised, its app hidden, on another Space, or closed but kept.
        case hidden
        /// Not listed at all.
        case missing
    }

    public enum Verdict: Equatable, Sendable {
        case onScreen
        /// Out of sight. `away` once it has been for long enough to say so.
        case hidden(away: Bool)
        /// Missing, but not for long enough to be sure. Don't capture; don't give up yet.
        case checking
        /// Gone for good: closed, or its app quit.
        case gone
    }

    /// Out of sight this long before he says so.
    public var awayAfter: TimeInterval
    /// Missing this long before he gives up on it.
    public var goneAfter: TimeInterval

    private var hiddenSince: TimeInterval?
    private var missingSince: TimeInterval?

    public init(awayAfter: TimeInterval = 1.0, goneAfter: TimeInterval = 0.5) {
        self.awayAfter = awayAfter
        self.goneAfter = goneAfter
    }

    public mutating func note(_ sighting: Sighting, at time: TimeInterval) -> Verdict {
        switch sighting {
        case .onScreen:
            hiddenSince = nil
            missingSince = nil
            return .onScreen
        case .hidden:
            missingSince = nil
            let since = hiddenSince ?? time
            hiddenSince = since
            return .hidden(away: time - since >= awayAfter)
        case .missing:
            let since = missingSince ?? time
            missingSince = since
            return time - since >= goneAfter ? .gone : .checking
        }
    }
}

/// Which windows the snail may be pointed at.
public enum WindowRules {
    /// Smaller than this is a palette or a stray helper, not something to inspect.
    public static let smallest: Double = 160
    /// System furniture that owns ordinary-looking windows.
    public static let notApps: Set<String> = ["Dock", "Window Server", "WindowManager", "Control Centre", "Control Center",
                                              "Notification Centre", "Notification Center", "Spotlight", "SystemUIServer"]

    /// An ordinary window of another app, big enough to inspect. Never one of Snag's own: not this
    /// process's windows, and not another copy of Snag's either (the installed app while a dev build
    /// runs). The perch is a floating panel, above layer 0, so it never qualifies.
    public static func isPickable(app: String, pid: Int32, layer: Int, alpha: Double, size: CGSize,
                                  ownPID: Int32, ownNames: Set<String>) -> Bool {
        layer == 0 && alpha > 0.05
            && pid != ownPID && !ownNames.contains(app) && !notApps.contains(app)
            && Double(size.width) >= smallest && Double(size.height) >= smallest
    }

    /// Why watching ended, once the window has gone.
    public static func goneReason(app: String, appStillRunning: Bool) -> String {
        appStillRunning ? "The window was closed." : "\(app) quit."
    }

    /// The window is listed but not on screen: minimised, its app hidden, on another Space, or closed
    /// by an app that keeps its windows (the window server can't tell these apart).
    public static let awayReason = "The window isn't on screen: it's minimised, hidden, closed or on another Space. Watching carries on when it's back."

    /// A folder for this session's pictures that isn't already taken, so two sessions started in the
    /// same second can't write over each other's screens.
    public static func sessionFolder(in root: URL, stamp: String, exists: (URL) -> Bool) -> URL {
        var folder = root.appendingPathComponent(stamp, isDirectory: true)
        var n = 2
        while exists(folder) {
            folder = root.appendingPathComponent("\(stamp) \(n)", isDirectory: true)
            n += 1
        }
        return folder
    }

    /// The name for a watched screen's picture, without ".png": "Simulator – 3". The number is the
    /// screen's place in this session, moved on past any name already on the walk-round (`taken`), so a
    /// second watch of the same app doesn't add another "Simulator – 1" beside the first.
    public static func screenName(app: String, number: Int, taken: Set<String>) -> String {
        // No slashes or colons in a file name.
        let name = app.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
        var n = max(1, number)
        while taken.contains("\(name) – \(n)") { n += 1 }
        return "\(name) – \(n)"
    }
}
