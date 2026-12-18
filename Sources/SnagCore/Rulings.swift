import CryptoKit
import Foundation

/// What the owner decided about one snag, kept with a copy of its screenshot so the inspector can be
/// marked against it later: a change to his rules, or a different model, should still raise the real
/// ones and stop raising the ones that were dismissed.
public struct Ruling: Codable, Equatable, Identifiable, Sendable {
    public enum Verdict: String, Codable, Sendable {
        /// He raised it and it was a real fault: the owner pressed Fixed, or a look again saw it gone.
        case real
        /// He raised it and the owner said it isn't a snag.
        case notASnag
        /// He didn't raise it. The owner wrote it in.
        case missed
    }

    public enum By: String, Codable, Sendable {
        case owner
        /// Ticked off by a look again after a fix: someone changed code for it, so it was real enough.
        case lookAgain
    }

    /// The snag's own id, so ruling on it twice keeps one record. A new id for one written in.
    public var id: UUID
    /// The screenshot's file name inside the store's `screens` folder.
    public var image: String
    public var screen: String?
    public var job: String
    public var title: String
    public var detail: String
    public var verdict: Verdict
    public var by: By
    public var at: Date
    /// True when a look again ticked it off and it was kept with the picture he raised it on. Rulings a
    /// look again made before 0.4.2 have none: they were kept with the new capture, the fixed screen,
    /// which can't show the fault, so they are left out of a run (`Scorecard.usable`).
    public var pictureFromBefore: Bool? = nil
    /// The snag's kind (`Snag.kind`), when he gave one.
    public var kind: String? = nil

    /// The fault in words, as a judge is given it.
    public var said: String { detail.isEmpty ? title : "\(title): \(detail)" }
}

public struct RulingStore: Sendable {
    public let folder: URL

    public init(folder: URL = AppFolders.support.appendingPathComponent("rulings", isDirectory: true)) {
        self.folder = folder
    }

    public var file: URL { folder.appendingPathComponent("rulings.json") }
    public var screens: URL { folder.appendingPathComponent("screens", isDirectory: true) }

    /// The rulings as they are on disk: each read on its own, so one bad one doesn't lose the rest.
    struct Read {
        var rulings: [Ruling] = []
        /// Some couldn't be read and were left out.
        var dropped = false
        /// The file is there but isn't a list Snag can read (or can't be read at all).
        var unreadable = false
    }

    func read() -> Read {
        guard FileManager.default.fileExists(atPath: file.path) else { return Read() }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let data = try? Data(contentsOf: file),
              let saved = try? decoder.decode([Lossy<Ruling>].self, from: data) else { return Read(unreadable: true) }
        let rulings = saved.compactMap(\.value)
        return Read(rulings: rulings, dropped: rulings.count != saved.count)
    }

    public func load() -> [Ruling] { read().rulings }

    /// The whole list, over the file. One that couldn't be read is moved aside first, and one with
    /// rulings that couldn't be read is copied aside, so none is lost for good. Throws without saving
    /// if that can't be done.
    private func save(_ rulings: [Ruling], over now: Read) throws {
        try KeptAside.prepare(file, unreadable: now.unreadable, dropped: now.dropped)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .iso8601
        try encoder.encode(rulings).write(to: file, options: .atomic)
    }

    /// A copy of the room's screenshot as it is now, so it outlives the job. Rulings on the same picture
    /// of a screen share one copy. A screen captured again (a look again, a fresh inspection) is a
    /// different picture and gets its own, so each ruling keeps the one it was made on. Returns its
    /// file name.
    private func keepScreenshot(of room: Room) throws -> String {
        let source = URL(fileURLWithPath: room.imagePath)
        let picture = try Data(contentsOf: source)
        let kind = source.pathExtension.isEmpty ? "png" : source.pathExtension.lowercased()
        try FileManager.default.createDirectory(at: screens, withIntermediateDirectories: true)
        // Copies used to be named for the room alone. One of those still serves while the picture is the same.
        let plain = "\(room.id.uuidString).\(kind)"
        if let kept = try? Data(contentsOf: screens.appendingPathComponent(plain)), kept == picture { return plain }
        let mark = SHA256.hash(data: picture).prefix(4).map { String(format: "%02x", $0) }.joined()
        let name = "\(room.id.uuidString)-\(mark).\(kind)"
        let copy = screens.appendingPathComponent(name)
        if !FileManager.default.fileExists(atPath: copy.path) {
            try picture.write(to: copy, options: .atomic)
        }
        return name
    }

    /// Keep what was decided about a snag he raised. Deciding again replaces the earlier record.
    public func record(_ snag: Snag, on room: Room, job: String, verdict: Ruling.Verdict, by: Ruling.By, at: Date = Date()) throws {
        let image = try keepScreenshot(of: room)
        try add([Ruling(id: snag.id, image: image, screen: room.screen, job: job, title: snag.title, detail: snag.detail,
                        verdict: verdict, by: by, at: at, kind: snag.kind)])
    }

    /// One decision about a snag he raised, for `record(_:)`.
    public struct Decision: Sendable {
        public var snag: Snag
        public var room: Room
        public var job: String
        public var verdict: Ruling.Verdict
        public var by: Ruling.By
        /// See `Ruling.pictureFromBefore`. Only `tickedOff` sets it.
        public var pictureFromBefore: Bool? = nil

        public init(_ snag: Snag, on room: Room, job: String, verdict: Ruling.Verdict, by: Ruling.By) {
            self.snag = snag; self.room = room; self.job = job; self.verdict = verdict; self.by = by
        }
    }

    /// What a look again ticked off, as decisions to keep: the snags it was asked about that are now
    /// fixed. Each is on the room as it was before the look again, because that picture shows the
    /// fault; the room afterwards may hold a new capture of the fixed screen. Record them before the
    /// earlier picture is cleared away.
    public static func tickedOff(before: Room, after: Room, asked: [UUID], job: String) -> [Decision] {
        after.snags.filter { $0.status == .fixed && asked.contains($0.id) }.map { snag in
            var decision = Decision(snag, on: before, job: job, verdict: .real, by: .lookAgain)
            decision.pictureFromBefore = true
            return decision
        }
    }

    /// Several decisions in one write. One whose screenshot can't be copied (it has gone) is left out
    /// rather than holding up the rest. Returns how many were kept.
    @discardableResult
    public func record(_ decisions: [Decision], at: Date = Date()) throws -> Int {
        var fresh: [Ruling] = []
        for decision in decisions {
            guard let image = try? keepScreenshot(of: decision.room) else { continue }
            fresh.append(Ruling(id: decision.snag.id, image: image, screen: decision.room.screen, job: decision.job,
                                title: decision.snag.title, detail: decision.snag.detail, verdict: decision.verdict,
                                by: decision.by, at: at, pictureFromBefore: decision.pictureFromBefore, kind: decision.snag.kind))
        }
        guard !fresh.isEmpty else { return 0 }
        try add(fresh)
        return fresh.count
    }

    /// Put these on the list, each in place of any earlier record of the same snag.
    private func add(_ fresh: [Ruling]) throws {
        var latest: [UUID: Ruling] = [:]
        var order: [UUID] = []
        for ruling in fresh {
            if latest[ruling.id] == nil { order.append(ruling.id) }
            latest[ruling.id] = ruling
        }
        let now = read()
        let all = now.rulings.filter { latest[$0.id] == nil } + order.compactMap { latest[$0] }
        try save(all, over: now)
    }

    /// Keep a fault the owner saw and he didn't.
    public func recordMissed(_ words: String, on room: Room, job: String, at: Date = Date()) throws {
        let image = try keepScreenshot(of: room)
        try add([Ruling(id: UUID(), image: image, screen: room.screen, job: job, title: JobSheet.oneLine(words), detail: "",
                        verdict: .missed, by: .owner, at: at)])
    }

    /// Set the records of these snags to exactly `records`, as they were, in one write. Each still
    /// names the screenshot copy it was kept with; one whose copy has gone since is kept all the same.
    func set(_ ids: Set<UUID>, to records: [Ruling]) throws {
        let now = read()
        let kept = records.filter { ids.contains($0.id) }
        let all = now.rulings.filter { !ids.contains($0.id) } + kept
        guard all != now.rulings else { return }
        try save(all, over: now)
    }

    /// The owner reopened it: the earlier decision no longer stands.
    public func forget(_ id: UUID) {
        let now = read()
        let kept = now.rulings.filter { $0.id != id }
        guard kept.count != now.rulings.count else { return }
        try? save(kept, over: now)
    }

    /// How the owner ruled on each kind of snag he raised: the kinds dismissed most come first, since
    /// those are the lines of the list that cost the owner most. Rulings with no kind aren't counted.
    public static func byKind(_ rulings: [Ruling]) -> [(kind: String, real: Int, notASnag: Int)] {
        var order: [String] = []
        var counts: [String: (real: Int, notASnag: Int)] = [:]
        for ruling in rulings where ruling.verdict != .missed {
            guard let kind = ruling.kind else { continue }
            if counts[kind] == nil { order.append(kind) }
            if ruling.verdict == .real { counts[kind, default: (0, 0)].real += 1 } else { counts[kind, default: (0, 0)].notASnag += 1 }
        }
        return order.map { (kind: $0, real: counts[$0]!.real, notASnag: counts[$0]!.notASnag) }
            .sorted { ($0.notASnag, -$0.real) > ($1.notASnag, -$1.real) }
    }

    /// The same, as lines to print. Empty when no ruling has a kind yet.
    public static func kindLines(_ rulings: [Ruling]) -> [String] {
        let kinds = byKind(rulings)
        guard !kinds.isEmpty else { return [] }
        let counted = rulings.filter { $0.kind != nil && $0.verdict != .missed }.count
        return ["By kind (\(counted) of \(rulings.count) rulings have one):"]
            + kinds.map { "- \($0.kind): \($0.real) real, \($0.notASnag) not a snag" }
    }

    /// "12 real, 5 not a snag, 2 he missed, on 9 screens."
    public static func tally(_ rulings: [Ruling]) -> String {
        guard !rulings.isEmpty else { return "None yet" }
        func count(_ verdict: Ruling.Verdict) -> Int { rulings.filter { $0.verdict == verdict }.count }
        let screens = Set(rulings.map(\.image)).count
        return "\(count(.real)) real, \(count(.notASnag)) not a snag, \(count(.missed)) he missed, on \(screens) \(screens == 1 ? "screen" : "screens")"
    }
}

// MARK: Marking the inspector against the owner's rulings

public extension Scorecard {
    struct RuledResult: Codable, Equatable, Sendable {
        public var ruling: Ruling
        /// Whether this inspection raised it. Nil if the judge couldn't be asked.
        public var raised: Bool?
        public var why: String?
    }

    struct ScreenResult: Codable, Equatable, Sendable {
        public var image: String
        public var screen: String?
        public var snags: [Found] = []
        public var rulings: [RuledResult] = []
        public var error: String?
    }

    struct RulingSummary: Codable, Equatable, Sendable {
        public var screens: Int
        /// Real faults he raised before: how many he still raises. Falling means a change lost something.
        public var real: Int
        public var realRaised: Int
        /// Faults the owner wrote in: how many he raises now. Rising means a change found something.
        public var missed: Int
        public var missedRaised: Int
        /// Things the owner dismissed: how many he raises again. Falling is better.
        public var dismissed: Int
        public var dismissedRaised: Int
        public var errored: Int
    }

    struct RulingRun: Codable, Equatable, Sendable {
        public var startedAt: Date
        public var taste: String
        public var summary: RulingSummary
        public var results: [ScreenResult]
        /// True when each inspection was reminded of its job's dismissals, as a real one is.
        public var reminded: Bool?
        /// The house rules each job's inspections were given, by job name. Nil when none were.
        public var house: [String: String]?
    }

    /// What an inspection of each job would be reminded of, going by the rulings: the job's most
    /// recent dismissals, in the words the "not a snag" list keeps them in.
    static func reminders(from rulings: [Ruling]) -> [String: [String]] {
        var byJob: [String: [String]] = [:]
        for ruling in rulings.filter({ $0.verdict == .notASnag }).sorted(by: { $0.at < $1.at }) {
            byJob[ruling.job, default: []].append(ruling.said)
        }
        return byJob.mapValues { Array($0.suffix(Rubric.maxNotSnagsInPrompt)) }
    }

    /// One inspection per screen, then one judge call per ruling on it. Screens come back in order.
    static func score(
        rulings: [Ruling], screens folder: URL, maxAtOnce: Int = Scorecard.maxAtOnce,
        inspect: @escaping @Sendable (String) async throws -> [Found],
        judge: @escaping @Sendable (String, [Found]) async throws -> Verdict,
        progress: @escaping @Sendable (ScreenResult) -> Void = { _ in }
    ) async -> [ScreenResult] {
        var order: [String] = []
        var byImage: [String: [Ruling]] = [:]
        for ruling in rulings {
            if byImage[ruling.image] == nil { order.append(ruling.image) }
            byImage[ruling.image, default: []].append(ruling)
        }
        var results = [ScreenResult?](repeating: nil, count: order.count)
        await withTaskGroup(of: (Int, ScreenResult).self) { group in
            var next = 0
            func start() {
                guard next < order.count else { return }
                let index = next, image = order[index], ruled = byImage[image] ?? []
                next += 1
                group.addTask {
                    var result = ScreenResult(image: image, screen: ruled.first?.screen)
                    do {
                        result.snags = Array(try await inspect(folder.appendingPathComponent(image).path).prefix(Rubric.maxSnagsPerRoom))
                    } catch {
                        result.error = "Inspector: \(error.localizedDescription)"
                        return (index, result)
                    }
                    for ruling in ruled {
                        guard !result.snags.isEmpty else {
                            result.rulings.append(RuledResult(ruling: ruling, raised: false, why: "The inspector listed no snags."))
                            continue
                        }
                        do {
                            let verdict = try await judge(ruling.said, result.snags)
                            result.rulings.append(RuledResult(ruling: ruling, raised: verdict.hit, why: verdict.why))
                        } catch {
                            result.rulings.append(RuledResult(ruling: ruling, raised: nil, why: "Judge: \(error.localizedDescription)"))
                        }
                    }
                    return (index, result)
                }
            }
            for _ in 0..<max(1, maxAtOnce) { start() }
            for await (index, result) in group {
                results[index] = result
                progress(result)
                start()
            }
        }
        return results.compactMap { $0 }
    }

    static func summariseRulings(_ results: [ScreenResult]) -> RulingSummary {
        let judged = results.filter { $0.error == nil }.flatMap(\.rulings).filter { $0.raised != nil }
        func count(_ verdict: Ruling.Verdict, raised: Bool? = nil) -> Int {
            judged.filter { $0.ruling.verdict == verdict && (raised == nil || $0.raised == raised) }.count
        }
        let unjudged = results.flatMap(\.rulings).filter { $0.raised == nil }.count
        return RulingSummary(
            screens: results.filter { $0.error == nil }.count,
            real: count(.real), realRaised: count(.real, raised: true),
            missed: count(.missed), missedRaised: count(.missed, raised: true),
            dismissed: count(.notASnag), dismissedRaised: count(.notASnag, raised: true),
            errored: results.filter { $0.error != nil }.count + unjudged)
    }

    /// The rulings a run can be marked against, and the ones it can't: those a look again ticked off
    /// while it still kept them with the new capture, whose picture is of the fixed screen.
    static func usable(_ rulings: [Ruling]) -> (usable: [Ruling], leftOut: [Ruling]) {
        var usable: [Ruling] = [], leftOut: [Ruling] = []
        for ruling in rulings {
            if ruling.by == .lookAgain, ruling.verdict == .real, ruling.pictureFromBefore != true { leftOut.append(ruling) } else { usable.append(ruling) }
        }
        return (usable, leftOut)
    }

    /// Says so when rulings were left out of a run. Nil when none were.
    static func leftOutLine(_ leftOut: [Ruling]) -> String? {
        leftOut.isEmpty ? nil : "Left out: \(leftOut.count) ticked off by a look again and kept with the picture from after the fix, which no longer shows it."
    }

    /// What a run will cost at most, before it is started: one inspection a screen and one judge a ruling.
    static func rulingCalls(_ rulings: [Ruling]) -> (screens: Int, judges: Int) {
        (Set(rulings.map(\.image)).count, rulings.count)
    }

    /// The real thing. Without `reminded`, no "not a snag" list goes in: the point is whether the rules
    /// alone get it right. With it, each screen's inspection is reminded of its job's dismissals as a
    /// real inspection is, which shows what the reminder does. The dismissals are the very ones being
    /// marked, so that says nothing about screens he hasn't seen.
    static func run(rulings: [Ruling], screens: URL, taste: String = Rubric.defaultTaste, model: String? = nil,
                    reminded: Bool = false, house: [String: String] = [:],
                    progress: @escaping @Sendable (ScreenResult) -> Void = { _ in }) async -> RulingRun {
        let reminders = reminded ? Scorecard.reminders(from: rulings) : [:]
        let jobs = Dictionary(rulings.map { ($0.image, $0.job) }, uniquingKeysWith: { first, _ in first })
        let started = Date()
        let results = await score(
            rulings: rulings, screens: screens,
            inspect: { path in
                let job = jobs[URL(fileURLWithPath: path).lastPathComponent] ?? ""
                let rubric = Rubric(taste: taste, notSnags: reminders[job] ?? [], houseRules: house[job] ?? "")
                return try await ClaudeCLI.inspect(imagePath: path, rubric: rubric, model: model, job: "Scorecard")
                    .snags.map { Found(title: $0.title, detail: $0.detail, severity: $0.severity) }
            },
            judge: { said, snags in try await askJudge(said: said, snags: snags) },
            progress: progress)
        return RulingRun(startedAt: started, taste: taste, summary: summariseRulings(results), results: results,
                         reminded: reminded, house: house.isEmpty ? nil : house)
    }

    static func markdown(for run: RulingRun) -> String {
        let s = run.summary
        var lines = [
            "# Snag scorecard: your rulings",
            "",
            "Run \(stamp(run.startedAt, "yyyy-MM-dd HH:mm")) on \(s.screens) \(s.screens == 1 ? "screen" : "screens")\(run.reminded == true ? ", each reminded of its job's dismissals" : ", with no reminder of what was dismissed")\(run.house.map { ", with house rules for \($0.keys.sorted().joined(separator: ", "))" } ?? "").",
            "",
            "- Real faults still raised: **\(s.realRaised) of \(s.real)** (he raised these before, so a drop means a change lost something)",
            "- Faults you wrote in, now raised: **\(s.missedRaised) of \(s.missed)**",
            "- Dismissed things raised again: **\(s.dismissedRaised) of \(s.dismissed)** (lower is better)",
            "- Errored (left out of every count above): \(s.errored)",
            "",
            "| Screen | Ruling | What | This run | Judge |",
            "| --- | --- | --- | --- | --- |",
        ]
        for screen in run.results {
            let name = cell(screen.screen ?? screen.image)
            if let error = screen.error { lines.append("| \(name) | | | error | \(cell(error)) |"); continue }
            for item in screen.rulings {
                let outcome = item.raised.map { $0 ? "raised" : "not raised" } ?? "error"
                lines.append("| \(name) | \(item.ruling.verdict.rawValue) | \(cell(item.ruling.title)) | \(outcome) | \(cell(item.why ?? "")) |")
            }
        }
        lines += ["", "## Taste used", "", "```", run.taste, "```"]
        return lines.joined(separator: "\n")
    }

    static func save(_ run: RulingRun, to folder: URL) throws -> (report: URL, json: URL) {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let name = "rulings-\(stamp(run.startedAt, "yyyy-MM-dd-HHmmss"))"
        let report = folder.appendingPathComponent("\(name).md")
        let json = folder.appendingPathComponent("\(name).json")
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .iso8601
        try Data(markdown(for: run).utf8).write(to: report, options: .atomic)
        try encoder.encode(run).write(to: json, options: .atomic)
        return (report, json)
    }
}
