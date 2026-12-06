import Foundation

/// Measures the inspector against faults the owner really reported, so a change to the rubric gets a number.
///
/// Each case is a screenshot and what the owner said about it. The inspector looks at the screenshot without
/// seeing those words; a judge then says whether any snag it listed is the fault the owner meant.
public enum Scorecard {
    public enum Kind: String, Codable, Sendable {
        /// The owner named a fault. Scored.
        case fault
        /// The owner said it looked fine. Any snag here is a false alarm.
        case control
        /// The owner's comment names no specific fault, so there's nothing to match against. Not scored.
        case vague
    }

    public struct Case: Codable, Equatable, Sendable {
        public var id: String
        /// Relative to the cases file.
        public var image: String
        /// The owner's own words about this screenshot.
        public var said: String
        public var kind: Kind

        public init(id: String, image: String, said: String, kind: Kind) {
            self.id = id; self.image = image; self.said = said; self.kind = kind
        }
    }

    public struct Found: Codable, Equatable, Sendable {
        public var title: String
        public var detail: String
        public var severity: Severity

        public init(title: String, detail: String, severity: Severity) {
            self.title = title; self.detail = detail; self.severity = severity
        }
    }

    /// The judge's answer for one fault case.
    public struct Verdict: Codable, Equatable, Sendable {
        public var hit: Bool
        /// 1-based position of the matching snag.
        public var rank: Int?
        public var why: String

        public init(hit: Bool, rank: Int? = nil, why: String) {
            self.hit = hit; self.rank = rank; self.why = why
        }
    }

    public struct CaseResult: Codable, Equatable, Sendable {
        public var id: String
        public var kind: Kind
        public var said: String
        public var snags: [Found]
        /// Only set on fault cases that were judged.
        public var hit: Bool?
        public var rank: Int?
        public var why: String?
        public var error: String?

        public init(id: String, kind: Kind, said: String, snags: [Found] = [], hit: Bool? = nil, rank: Int? = nil, why: String? = nil, error: String? = nil) {
            self.id = id; self.kind = kind; self.said = said; self.snags = snags
            self.hit = hit; self.rank = rank; self.why = why; self.error = error
        }
    }

    public struct Summary: Codable, Equatable, Sendable {
        /// Fault cases that were inspected and judged. Errored ones are left out, not counted as misses.
        public var faults: Int
        public var found: Int
        /// Found, and it was the first snag listed.
        public var foundFirst: Int
        public var missed: [String]
        /// Snags raised on fault cases that were not the owner's fault.
        public var extras: Int
        public var extrasPerScreen: Double
        public var controls: Int
        /// Control screens that came back with any snags.
        public var falseAlarms: Int
        public var falseAlarmSnags: Int
        public var vague: Int
        public var errored: [String]
    }

    public struct Run: Codable, Equatable, Sendable {
        public var startedAt: Date
        public var casesFile: String
        /// The exact taste text used, so two runs can be compared.
        public var taste: String
        public var summary: Summary
        public var results: [CaseResult]

        public init(startedAt: Date, casesFile: String, taste: String, results: [CaseResult]) {
            self.startedAt = startedAt; self.casesFile = casesFile; self.taste = taste
            self.results = results; self.summary = Scorecard.summarise(results)
        }
    }

    public static let maxAtOnce = 3

    // MARK: Cases

    public static func loadCases(from file: URL) throws -> [Case] {
        try JSONDecoder().decode([Case].self, from: Data(contentsOf: file))
    }

    // MARK: The judge

    public static let judgeSchema = """
    {"type":"object","properties":{"hit":{"type":"boolean"},"rank":{"type":["integer","null"]},"why":{"type":"string"}},"required":["hit","rank","why"]}
    """

    public static func judgePrompt(said: String, snags: [Found]) -> String {
        let list = snags.enumerated().map { "\($0.offset + 1). \($0.element.title): \($0.element.detail)" }.joined(separator: "\n")
        return """
        You are marking an interface inspector's work. The owner of an app looked at a screenshot and reported a fault. The inspector looked at the same screenshot, without seeing the owner's words, and listed snags. Decide whether any one snag is the fault the owner meant.

        The owner said:
        <owner>
        \(said)
        </owner>

        The inspector's snags:
        <snags>
        \(list)
        </snags>

        Be strict:
        - A hit means the same element AND the same fault. A snag about the same area of the screen, or about the same element with a different complaint, is a miss.
        - The wording will differ. Go by what is being pointed at and what is wrong with it.
        - If the owner names more than one fault, a snag that clearly matches any one of them is a hit.
        - If more than one snag matches, give the first.
        - You can't see the screenshot. Judge from the words alone, and if you're unsure, it's a miss.

        `hit`: true or false. `rank`: the number of the matching snag, or null on a miss. `why`: one plain sentence.
        """
    }

    /// The second Claude Code call: words in, verdict out, no tools at all.
    public static func askJudge(said: String, snags: [Found]) async throws -> Verdict {
        let data = try await ClaudeCLI.run(prompt: judgePrompt(said: said, snags: snags), schema: judgeSchema, tools: [], workingDirectory: FileManager.default.temporaryDirectory, name: "Snag: scorecard judge")
        return try ClaudeCLI.decode(data, as: Verdict.self)
    }

    /// The judge's rank is only kept if it's a hit and points at a snag that exists.
    static func checked(_ verdict: Verdict, snagCount: Int) -> Verdict {
        var verdict = verdict
        if let rank = verdict.rank, !verdict.hit || rank < 1 || rank > snagCount { verdict.rank = nil }
        return verdict
    }

    // MARK: Running

    /// Inspect one case and, if it's a fault case, have it judged. `inspect` and `judge` are passed in so tests need no network.
    public static func score(
        _ item: Case, imagePath: String,
        inspect: @Sendable (String) async throws -> [Found],
        judge: @Sendable (String, [Found]) async throws -> Verdict
    ) async -> CaseResult {
        var result = CaseResult(id: item.id, kind: item.kind, said: item.said)
        do {
            // The owner only ever sees the first few, so only those are scored.
            result.snags = Array(try await inspect(imagePath).prefix(Rubric.maxSnagsPerRoom))
        } catch {
            result.error = "Inspector: \(error.localizedDescription)"
            return result
        }
        guard item.kind == .fault else { return result }
        guard !result.snags.isEmpty else {
            // Nothing to match against, so don't pay for a judge.
            result.hit = false
            result.why = "The inspector listed no snags."
            return result
        }
        do {
            let verdict = checked(try await judge(item.said, result.snags), snagCount: result.snags.count)
            result.hit = verdict.hit
            result.rank = verdict.rank
            result.why = verdict.why
        } catch {
            result.error = "Judge: \(error.localizedDescription)"
        }
        return result
    }

    /// Run every case, a few at a time. Results come back in the order of the cases file.
    public static func run(
        cases: [Case], relativeTo folder: URL, maxAtOnce: Int = Scorecard.maxAtOnce,
        inspect: @escaping @Sendable (String) async throws -> [Found],
        judge: @escaping @Sendable (String, [Found]) async throws -> Verdict,
        progress: @escaping @Sendable (CaseResult) -> Void = { _ in }
    ) async -> [CaseResult] {
        var results = [CaseResult?](repeating: nil, count: cases.count)
        await withTaskGroup(of: (Int, CaseResult).self) { group in
            var next = 0
            func start() {
                guard next < cases.count else { return }
                let index = next, item = cases[index]
                next += 1
                group.addTask {
                    let path = URL(fileURLWithPath: item.image, relativeTo: folder).standardizedFileURL.path
                    return (index, await score(item, imagePath: path, inspect: inspect, judge: judge))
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

    /// The real thing: Claude Code inspects with this taste, Claude Code judges.
    /// No "not a snag" list goes in, so the owner's personal dismissals never skew the score.
    public static func run(casesFile: URL, taste: String = Rubric.defaultTaste, progress: @escaping @Sendable (CaseResult) -> Void = { _ in }) async throws -> Run {
        let cases = try loadCases(from: casesFile)
        let rubric = Rubric(taste: taste, notSnags: [])
        let started = Date()
        let results = await run(
            cases: cases, relativeTo: casesFile.deletingLastPathComponent(),
            inspect: { path in
                try await ClaudeCLI.inspect(imagePath: path, rubric: rubric).snags.map { Found(title: $0.title, detail: $0.detail, severity: $0.severity) }
            },
            judge: { said, snags in try await askJudge(said: said, snags: snags) },
            progress: progress
        )
        return Run(startedAt: started, casesFile: casesFile.path, taste: taste, results: results)
    }

    // MARK: The sums

    public static func summarise(_ results: [CaseResult]) -> Summary {
        let finished = results.filter { $0.error == nil }
        let faults = finished.filter { $0.kind == .fault }
        let hits = faults.filter { $0.hit == true }
        let controls = finished.filter { $0.kind == .control }
        let alarms = controls.filter { !$0.snags.isEmpty }
        // On a hit, one of the snags was the owner's fault; the rest are extras.
        let extras = faults.reduce(0) { $0 + $1.snags.count - ($1.hit == true ? 1 : 0) }
        return Summary(
            faults: faults.count,
            found: hits.count,
            foundFirst: hits.filter { $0.rank == 1 }.count,
            missed: faults.filter { $0.hit != true }.map(\.id),
            extras: extras,
            extrasPerScreen: faults.isEmpty ? 0 : Double(extras) / Double(faults.count),
            controls: controls.count,
            falseAlarms: alarms.count,
            falseAlarmSnags: alarms.reduce(0) { $0 + $1.snags.count },
            vague: finished.filter { $0.kind == .vague }.count,
            errored: results.filter { $0.error != nil }.map(\.id)
        )
    }

    // MARK: Report

    public static func markdown(for run: Run) -> String {
        let s = run.summary
        var lines = [
            "# Snag scorecard",
            "",
            "Run \(stamp(run.startedAt, "yyyy-MM-dd HH:mm")) on `\(run.casesFile)`.",
            "",
            "## Summary",
            "",
            "- Faults found: **\(s.found) of \(s.faults)**",
            "- Found as the first-listed snag: \(s.foundFirst)",
            "- Extras (snags on fault screens that weren't the owner's fault): \(s.extras), \(String(format: "%.1f", s.extrasPerScreen)) per screen",
            "- False alarms: \(s.falseAlarms) of \(s.controls) control \(s.controls == 1 ? "screen" : "screens") came back with snags (\(s.falseAlarmSnags) \(s.falseAlarmSnags == 1 ? "snag" : "snags"))",
            "- Missed: \(s.missed.isEmpty ? "none" : s.missed.joined(separator: ", "))",
            "- Not scored (vague comment): \(s.vague)",
            "- Errored (left out of every count above): \(s.errored.isEmpty ? "none" : s.errored.joined(separator: ", "))",
            "",
            "## Cases",
            "",
            "| Case | Kind | Owner said | Result | Snags raised | Judge |",
            "| --- | --- | --- | --- | --- | --- |",
        ]
        for result in run.results {
            let snags = result.snags.enumerated().map { "\($0.offset + 1). \($0.element.title)" }.joined(separator: "<br>")
            let note = result.error ?? result.why ?? ""
            lines.append("| \(result.id) | \(result.kind.rawValue) | \(cell(result.said)) | \(outcome(result)) | \(snags.isEmpty ? "none" : cell(snags)) | \(cell(note)) |")
        }
        lines += ["", "## Taste used", "", "```", run.taste, "```"]
        return lines.joined(separator: "\n")
    }

    public static func outcome(_ result: CaseResult) -> String {
        if result.error != nil { return "error" }
        switch result.kind {
        case .fault:
            guard result.hit == true else { return "missed" }
            return result.rank.map { "found (snag \($0))" } ?? "found"
        case .control:
            return result.snags.isEmpty ? "clean" : "false alarm (\(result.snags.count))"
        case .vague:
            return "not scored"
        }
    }

    /// Keep a table cell on one row.
    static func cell(_ text: String) -> String {
        text.replacingOccurrences(of: "|", with: "\\|").replacingOccurrences(of: "\n", with: " ")
    }

    static func stamp(_ date: Date, _ format: String) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = format
        return formatter.string(from: date)
    }

    /// Write the report and the full results side by side, named by when the run started.
    public static func save(_ run: Run, to folder: URL) throws -> (report: URL, json: URL) {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let name = "scorecard-\(stamp(run.startedAt, "yyyy-MM-dd-HHmmss"))"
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
