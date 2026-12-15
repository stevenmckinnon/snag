import SwiftUI
import SnagCore

/// The inspector: a snail in a white site hat, clipboard in tow. Slow, thorough, misses nothing.
/// Drawn from a character grid so he stays crisp at any size.
struct SnailView: View {
    var pixel: CGFloat = 4
    var mood: SnailMood = .idle
    /// False for a single frame that never moves (the app icon).
    var animated = true

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.drawingToImage) private var drawingToImage
    /// When this mood began: his frames count from here, so each mood starts at its beginning.
    @State private var began = Date()

    private static let palette: [Character: Color] = [
        "S": Color(red: 0.80, green: 0.50, blue: 0.24),
        "s": Color(red: 0.55, green: 0.31, blue: 0.14),
        "B": Color(red: 0.95, green: 0.82, blue: 0.60),
        "b": Color(red: 0.80, green: 0.66, blue: 0.45),
        "W": Color.white,
        "w": Color(red: 0.80, green: 0.84, blue: 0.90),
        "K": Color(red: 0.10, green: 0.10, blue: 0.14),
        "C": Color(red: 0.97, green: 0.95, blue: 0.90),
        "c": Color(red: 0.60, green: 0.62, blue: 0.68),
        "R": Theme.major,
        "G": Theme.cleanOnBlueprint,
        "Z": Theme.chalk,
    ]

    static var columns: Int { SnailSprite.columns }
    static var rows: Int { SnailSprite.rows }

    var body: some View {
        Group {
            if !animated {
                sprite(SnailSprite.frame(.idle, tick: 0))
            } else if reduceMotion || drawingToImage {
                sprite(SnailSprite.frame(mood, tick: SnailSprite.stillTick))
            } else {
                // Stepped like an old game sprite, eight steps a second, but drawn again only on the
                // steps where his frame changes: idle and dozing hold still most of the time.
                TimelineView(SnailSchedule(began: began, mood: mood)) { context in
                    sprite(SnailSprite.frame(mood, tick: SnailSchedule.tick(at: context.date, since: began)))
                }
            }
        }
        .onChange(of: mood) { _, _ in began = Date() }
        .accessibilityHidden(true)
    }

    private func sprite(_ art: [String]) -> some View {
        Canvas { context, _ in
            for (row, line) in art.enumerated() {
                for (column, character) in line.enumerated() {
                    guard let colour = Self.palette[character] else { continue }
                    let rect = CGRect(x: CGFloat(column) * pixel, y: CGFloat(row) * pixel, width: pixel, height: pixel)
                    context.fill(Path(rect), with: .color(colour))
                }
            }
        }
        .frame(width: CGFloat(Self.columns) * pixel, height: CGFloat(Self.rows) * pixel)
    }
}

/// The moments his frame changes, and no others.
struct SnailSchedule: TimelineSchedule {
    var began: Date
    var mood: SnailMood

    private static var step: Double { 1.0 / Double(SnailSprite.framesPerSecond) }

    /// A hair past each step, so a date on the step never rounds down to the one before.
    static func tick(at date: Date, since began: Date) -> Int {
        max(0, Int(date.timeIntervalSince(began) / step + 0.001))
    }

    func entries(from startDate: Date, mode: TimelineScheduleMode) -> AnyIterator<Date> {
        var tick = Self.tick(at: startDate, since: began)
        var first = true
        let mood = mood, began = began
        return AnyIterator {
            if first { first = false; return startDate }
            guard let next = SnailSprite.nextChange(mood, after: tick) else { return nil }
            tick = next
            return began.addingTimeInterval(Double(next) * Self.step)
        }
    }
}

/// What he says. Dry, brief, on your side.
enum SnailLines {
    /// By the clock on this Mac.
    static func greeting(at date: Date = Date()) -> String {
        let hour = Calendar.current.component(.hour, from: date)
        return hour < 12 ? "Morning." : (hour < 18 ? "Afternoon." : "Evening.")
    }

    static var welcome: String { "\(greeting()) Show me round and I'll tell you what I'd send back." }
    static var sampleStart: String { "\(greeting()) I've brought a screen of my own. Watch what I do with it." }
    static var sampleDone: String {
        let count = SampleScreen.snags.count
        let words = ["No", "One", "Two", "Three", "Four", "Five", "Six", "Seven", "Eight", "Nine"]
        let number = count < words.count ? words[count] : "\(count)"
        return "\(number) \(count == 1 ? "snag" : "snags") on mine. Try Fixed and Not a snag, then show me yours."
    }
    static let signedIn = "Claude Code's signed in. Ready when you are."
    static let claudeFound = "Found Claude Code. Ready when you are."
    static let stillNoClaude = "Still can't find Claude Code. I've looked in the usual folders and asked your shell."
    static let stillSignedOut = "Claude Code still says it isn't signed in."
    static let installCopied = "Install line's on your clipboard. Paste it into Terminal, then come back."
    static let beforeILook = "Before I start: have a read of what this costs you."
    static let signingIn = "Terminal's open. Sign in there and I'll notice."
    static let sampleNoted = "Noted. I'd remember that on a real screen."

    static func inspecting(done: Int, of total: Int) -> String {
        "Having a look. \(done) of \(total) done. Don't rush me."
    }

    static func found(_ count: Int, rooms: Int) -> String {
        switch count {
        case 0: return "Nothing. Either it's good or I need new glasses."
        case 1: return "One snag. Could be worse. Usually is."
        default: return rooms == 1 ? "\(count) snags, all on one screen. Stickers are on." : "\(count) snags across \(rooms) screens. Stickers are on."
        }
    }

    static let signedOff = "Signed off. Lovely job. I'll see myself out."

    static func pickedUp(open: Int) -> String {
        open == 0 ? "Back again. Nothing open from last time." : "Back again. \(open) still open from last time."
    }

    static func onJob(_ name: String, open: Int) -> String {
        switch open {
        case 0: return "\(name). Nothing open on this one."
        case 1: return "\(name). One snag still open."
        default: return "\(name). \(open) snags still open."
        }
    }

    static func watching(_ app: String, automatic: Bool = false) -> String {
        automatic
            ? "I'm on \(app). Use it as normal and I'll look at each screen you land on."
            : "I'm on \(app). Click me when there's a screen you want looked at."
    }

    static let stoppedWatching = "Stopped watching. The list is still here."
    static let lookingAgain = "Having another look. Hold still."
    static let differentScreen = "That's a different screen. Put the right one up and ask again."

    static func rechecked(fixed: Int, left: Int) -> String {
        switch (fixed, left) {
        case (0, _): return "Had another look. Nothing's changed."
        case (_, 0): return "All fixed on this one. Good."
        default: return "\(fixed) fixed, \(left) still there."
        }
    }

    static func handedOver(_ project: String) -> String {
        "Opened Claude Code in \(project) with the job sheet."
    }
    static func reloading(_ host: String) -> String { "Loading it again from \(host)." }
    static func accepted(_ count: Int) -> String { "Ticked off \(count) on your agent's word." }
    static func houseRulesKept(_ count: Int) -> String { "Noted. \(count) house \(count == 1 ? "rule" : "rules") for this job from the next screen." }
    static let houseRulesCleared = "No house rules for this job, then. I'll go by eye."
    static func agreed(_ count: Int) -> String { "Fair enough. \(count) struck off as not snags." }
    static let claimsHeld = "Looked at the lot. Your agent's fixes hold."
    static func claimsLeft(_ count: Int) -> String {
        "Looked at the lot. \(count) that your agent called fixed \(count == 1 ? "is" : "are") still there, and back on its list."
    }
    static let missedNoted = "Fair. That's one I'll be marked on."
    static let noted = "Noted. Won't raise that on this job again."
    static func agentAsked(_ site: String) -> String { "Your agent's asked me to look at \(site). On it." }
    static func agentAllowed(_ count: Int) -> String { "Right. Your agent can have another \(count) out of me." }
    static let promptCopied = "Prompt's on your clipboard. Paste it where your agent is."

    static func agentSaid(fixed: Int, queried: Int) -> String {
        var parts: [String] = []
        if fixed > 0 { parts.append("\(fixed == 1 ? "1 is" : "\(fixed) are") fixed") }
        if queried > 0 { parts.append("\(queried == 1 ? "1 isn't a snag" : "\(queried) aren't snags")") }
        let ending = queried == 0 ? "I'll believe it when I've looked again." : (fixed == 0 ? "Your call, not theirs." : "I'll look again; the rest is your call.")
        return "Your agent says \(parts.joined(separator: " and ")). \(ending)"
    }

    static let copied = "Snag list's on your clipboard. Hand it to whoever's fixing."
}
