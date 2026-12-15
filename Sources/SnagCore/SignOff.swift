import Foundation

/// The owner's sign-off on a job: when, and what the list held at that moment. Stored on the job's
/// walk-round. What un-signs it: anything that leaves something open or not looked at again (a new
/// screen, a fresh inspection, a reopened or put-back snag, a snag the owner raises). Closing snags
/// and removing screens don't.
public struct SignOff: Codable, Equatable, Sendable {
    /// What the list held when it was signed off.
    public struct Counts: Codable, Equatable, Sendable {
        public var screens: Int
        public var fixed: Int
        public var dismissed: Int

        public init(screens: Int, fixed: Int, dismissed: Int) {
            self.screens = screens; self.fixed = fixed; self.dismissed = dismissed
        }

        public init(_ round: WalkRound) {
            let snags = round.rooms.flatMap(\.snags)
            self.init(screens: round.rooms.count, fixed: snags.filter { $0.status == .fixed }.count,
                      dismissed: snags.filter { $0.status == .notASnag }.count)
        }

        enum CodingKeys: String, CodingKey { case screens, fixed, dismissed }

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            screens = c.lenient(Int.self, .screens, or: 0, decoder)
            fixed = c.lenient(Int.self, .fixed, or: 0, decoder)
            dismissed = c.lenient(Int.self, .dismissed, or: 0, decoder)
        }
    }

    public var at: Date
    /// Nil for a sign-off from before they were kept as records: only its date is known.
    public var counts: Counts?

    public init(at: Date, counts: Counts? = nil) {
        self.at = at; self.counts = counts
    }

    /// Signed off now (or at `at`), counted from these screens as they are.
    public init(at: Date = Date(), counting round: WalkRound) {
        self.init(at: at, counts: Counts(round))
    }

    enum CodingKeys: String, CodingKey { case at, counts }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        at = try c.decode(Date.self, forKey: .at)
        counts = c.lenientOptional(Counts.self, .counts, decoder)
    }

    /// "15 December 2026", in the Mac's own time zone.
    public static func day(_ date: Date, timeZone: TimeZone = .current) -> String {
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_GB")
        format.timeZone = timeZone
        format.dateFormat = "d MMMM yyyy"
        return format.string(from: date)
    }

    /// "Signed off by the owner on 15 December 2026"
    public func line(timeZone: TimeZone = .current) -> String {
        "Signed off by the owner on \(Self.day(at, timeZone: timeZone))"
    }

    /// "Signed off on 15 December 2026", as the app shows it to the owner.
    public func lineInApp(timeZone: TimeZone = .current) -> String {
        "Signed off on \(Self.day(at, timeZone: timeZone))"
    }

    /// Both lines as one, for VoiceOver: "Signed off on 15 December 2026. 3 screens and 2 snags fixed."
    public func spokenInApp(timeZone: TimeZone = .current) -> String {
        lineInApp(timeZone: timeZone) + "." + (countsLine.map { " \($0)." } ?? "")
    }

    /// "12 screens, 30 snags fixed and 4 dismissed", leaving out what is none ("3 screens" when
    /// nothing was fixed or dismissed). Nil when the counts weren't kept.
    public var countsLine: String? {
        guard let counts else { return nil }
        func n(_ count: Int, _ noun: String) -> String { "\(count) \(noun)\(count == 1 ? "" : "s")" }
        var closed: [String] = []
        if counts.fixed > 0 { closed.append("\(n(counts.fixed, "snag")) fixed") }
        if counts.dismissed > 0 { closed.append(counts.fixed > 0 ? "\(counts.dismissed) dismissed" : "\(n(counts.dismissed, "snag")) dismissed") }
        let screens = n(counts.screens, "screen")
        switch closed.count {
        case 0: return screens
        case 1: return "\(screens) and \(closed[0])"
        default: return "\(screens), \(closed[0]) and \(closed[1])"
        }
    }
}

public extension WalkRound {
    /// Sign it off now, if there is something to sign off. False when there isn't.
    @discardableResult
    mutating func signOff(at date: Date = Date()) -> Bool {
        guard canSignOff else { return false }
        signOff = SignOff(at: date, counting: self)
        return true
    }
}

public extension JobBook {
    /// Put a job's sign-off back as it was (undo, redo). One with no counts is counted now.
    mutating func setSignOff(_ record: SignOff?, for id: Job.ID) {
        updateRound(of: id) { round in
            var record = record
            if record != nil, record?.counts == nil { record?.counts = SignOff.Counts(round) }
            round.signOff = record
        }
    }
}
