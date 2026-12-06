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

    public func load() -> [Ruling] {
        guard let data = try? Data(contentsOf: file) else { return [] }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return ((try? decoder.decode([Lossy<Ruling>].self, from: data)) ?? []).compactMap(\.value)
    }

    private func save(_ rulings: [Ruling]) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .iso8601
        try encoder.encode(rulings).write(to: file, options: .atomic)
    }

    /// A copy of the room's screenshot, kept under the room's id so every ruling on that screen shares
    /// it and it outlives the job. Returns its file name.
    private func keepScreenshot(of room: Room) throws -> String {
        let source = URL(fileURLWithPath: room.imagePath)
        let name = "\(room.id.uuidString).\(source.pathExtension.isEmpty ? "png" : source.pathExtension.lowercased())"
        let copy = screens.appendingPathComponent(name)
        try FileManager.default.createDirectory(at: screens, withIntermediateDirectories: true)
        if !FileManager.default.fileExists(atPath: copy.path) {
            try FileManager.default.copyItem(at: source, to: copy)
        }
        return name
    }

    /// Keep what was decided about a snag he raised. Deciding again replaces the earlier record.
    public func record(_ snag: Snag, on room: Room, job: String, verdict: Ruling.Verdict, by: Ruling.By, at: Date = Date()) throws {
        let image = try keepScreenshot(of: room)
        var all = load().filter { $0.id != snag.id }
        all.append(Ruling(id: snag.id, image: image, screen: room.screen, job: job, title: snag.title, detail: snag.detail,
                          verdict: verdict, by: by, at: at))
        try save(all)
    }

    /// Keep a fault the owner saw and he didn't.
    public func recordMissed(_ words: String, on room: Room, job: String, at: Date = Date()) throws {
        let image = try keepScreenshot(of: room)
        var all = load()
        all.append(Ruling(id: UUID(), image: image, screen: room.screen, job: job, title: JobSheet.oneLine(words), detail: "",
                          verdict: .missed, by: .owner, at: at))
        try save(all)
    }

    /// The owner reopened it: the earlier decision no longer stands.
    public func forget(_ id: UUID) {
        let all = load()
        let kept = all.filter { $0.id != id }
        guard kept.count != all.count else { return }
        try? save(kept)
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
