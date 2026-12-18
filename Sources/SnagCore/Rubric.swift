import Foundation

/// What the inspector is told to look for, and what it has been told to leave alone.
public struct Rubric: Sendable {
    /// The owner's taste. Distilled from faults they've reported on their own apps.
    public var taste: String
    /// Snags the owner dismissed on the job being inspected. Newest last.
    public var notSnags: [String]
    /// What the owner says about the design of the job being inspected (see `HouseRules`).
    public var houseRules: String

    public init(taste: String = Rubric.defaultTaste, notSnags: [String] = [], houseRules: String = "") {
        self.taste = taste; self.notSnags = notSnags; self.houseRules = houseRules
    }

    public static let maxSnagsPerRoom = 4
    /// Only a job's most recent dismissals go in the prompt. They stop him raising the same thing on the
    /// same screens; what carries from one job to the next is a rule in the taste, not this list.
    public static let maxNotSnagsInPrompt = 15

    /// Scored against the owner's own reports with `Snag --scorecard`; re-run it before changing this.
    public static let defaultTaste = """
    - Alignment: things in a row share an edge or a baseline. A page has one left margin, not two. Menu options line up with their icons.
    - Spacing: gaps between like things are even. An icon sits close to its label. Nothing is cramped against an edge, and nothing has far more room than it needs.
    - Balance: padding inside a container matches left to right and top to bottom. In a list or sidebar row, the room after the trailing value matches the room before the leading label. No large unexplained gap on one side. Content is not stranded in a corner of an empty area.
    - Full width: dividers, progress bars, timelines and highlight bands run the full width of what they belong to, and match their neighbours. Every divider in one list starts and ends at the same place.
    - Rows: a control that belongs with a title sits on the title's row, not on a row of its own.
    - Overlap and clipping: nothing sits over or under a nav bar, a title or the subject of an image. No text is cut off mid-word. Buttons and controls keep clear of the screen edge and the safe area, with the same inset on each side. Bottom bars sit flush, with no stray band beneath them.
    - Artwork: the subject of a poster or cover is not cropped or covered, and the art sits squarely in its frame.
    - Consistency: the same control has the same colour, shape and size everywhere. Cards in one row are the same height. Inputs in one form share one fill. Corner radii match between an image and its frame and between sibling cards.
    - Colour meaning: red is for destructive actions and errors only. Nothing looks like a warning by accident.
    - Out of place: leftover debug or internal labels, stray dividers, a title shown twice, an empty container, placeholder content left in, a control that doesn't match the rest of the app, an odd shadow.
    - Materials: a bar over artwork blends into it. No hard bands, smears or muddy tints.
    """

    /// What the edge of a capture may cut without it being a fault. Only the cut is excused, and only where
    /// content really carries on: a lone title or control cut at a side is overflow, on any kind of capture.
    public static let edgeRule = """
    The screenshot may be one part of something bigger: one screen of a long page, or a window scrolled part-way. What is cut by the top or bottom edge of the image carries on past it, and so does a list or carousel of like items that runs off a side. Being cut there is not a snag; anything else wrong in the part you can see still is. A single title, label, button or control cut off at a side edge is different: it has not been made to fit, and is a snag.
    """

    public static let schema = """
    {"type":"object","properties":{"screen":{"type":"string"},"snags":{"type":"array","items":{"type":"object","properties":{"title":{"type":"string"},"detail":{"type":"string"},"severity":{"type":"string","enum":["major","minor"]},"box":{"type":"object","properties":{"x":{"type":"number"},"y":{"type":"number"},"w":{"type":"number"},"h":{"type":"number"}},"required":["x","y","w","h"]}},"required":["title","detail","severity","box"]}}},"required":["screen","snags"]}
    """

    /// For a snag that comes under none of the owner's lines.
    public static let otherKind = "Other"

    /// The names of the lines in a list of what counts as a snag: "Spacing" from "- Spacing: gaps are
    /// even." A line needs a short name before its first colon to have one, so a list the owner wrote
    /// as plain sentences has none. In order, each once.
    public static func kinds(in taste: String) -> [String] {
        var kinds: [String] = []
        for line in taste.split(whereSeparator: \.isNewline) {
            let text = line.trimmingCharacters(in: .whitespaces)
            guard text.hasPrefix("- "), let colon = text.firstIndex(of: ":") else { continue }
            let name = text[text.index(text.startIndex, offsetBy: 2)..<colon].trimmingCharacters(in: .whitespaces)
            guard !name.isEmpty, name.count <= 24, name.split(separator: " ").count <= 3,
                  !kinds.contains(where: { $0.caseInsensitiveCompare(name) == .orderedSame }),
                  name.caseInsensitiveCompare(otherKind) != .orderedSame else { continue }
            kinds.append(name)
        }
        return kinds
    }

    /// The reply he is held to. When the owner's list has named lines, each snag also says which it
    /// comes under, so the kinds the owner dismisses most can be counted (`RulingStore.byKind`).
    public var schema: String {
        let kinds = Rubric.kinds(in: taste)
        guard !kinds.isEmpty else { return Rubric.schema }
        let names = (kinds + [Rubric.otherKind]).map { "\"\($0.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\""))\"" }.joined(separator: ",")
        return Rubric.schema
            .replacingOccurrences(of: #""box":{"type":"object""#, with: #""kind":{"type":"string","enum":[\#(names)]},"box":{"type":"object""#)
            .replacingOccurrences(of: #""required":["title","detail","severity","box"]"#, with: #""required":["title","detail","severity","box","kind"]"#)
    }

    public func prompt(imagePath: String) -> String {
        var text = """
        You are a snagging inspector for app interfaces. A snag is a visible fault in a finished screen, the kind an owner with a sharp eye would send back.

        Read the screenshot at \(imagePath) and inspect it. Look at nothing else.

        What this owner counts as a snag:
        \(taste)

        Rules:
        - Report only what is visibly wrong in this image. No feature ideas, no opinions on the copy, nothing about demo content.
        - Photos, video frames, posters and artwork shown inside the interface are content, not interface. Don't snag what is in them (a line, a pattern, a timecode, colours in the picture); do snag how the interface frames, crops or covers them.
        - \(Rubric.edgeRule)
        - At most \(Rubric.maxSnagsPerRoom) snags, most noticeable first. Fewer is better. If the screen is fine, return an empty list; a clean screen is a normal result.
        - Each snag names the element and says what is wrong with it.
        - `title`: under 8 words. `detail`: one or two plain sentences.
        - `severity`: "major" if it would hold up a release, otherwise "minor".
        - `box`: the faulty region as fractions of the image's width and height, origin top-left.
        - `screen`: the device and screen in a few words, e.g. "iPad, Live TV channel grid".
        """
        if !Rubric.kinds(in: taste).isEmpty {
            text += "\n- `kind`: the line of the owner's list above that it comes under, by that line's name. \"\(Rubric.otherKind)\" if it comes under none of them. Choosing a kind is only a label: it doesn't make something a snag."
        }
        let house = HouseRules.lines(houseRules)
        if !house.isEmpty {
            text += "\n\nWhat the owner says about this app's design:\n"
            text += house.map { "- \($0)" }.joined(separator: "\n")
            text += "\nWhere that says something is deliberate, don't raise it. Where it says how things are meant to look, a screen that visibly breaks it is a snag. It covers only what it says: anything else that looks wrong is still a snag."
        }
        let recent = notSnags.suffix(Rubric.maxNotSnagsInPrompt)
        if !recent.isEmpty {
            // Each is one element on one screen of this job, not a lesson: "or anything of the same kind"
            // here once hid a real fault on five screens (`Snag --rulings --run --reminded` is the check).
            text += "\n\nThe owner has already looked at these on this app and said they are not snags. Don't raise them again where you see the same element:\n"
            text += recent.map { "- \($0)" }.joined(separator: "\n")
            text += "\nEach is about that one element only. A different element with a similar fault is still a snag, and so is a different fault on the same element."
        }
        return text
    }
}

/// What the owner has dismissed, each kept with the job it was dismissed on.
public struct NotSnagStore: Sendable {
    public struct Entry: Codable, Equatable, Sendable {
        public var line: String
        /// Nil for a dismissal from before they were kept by job.
        public var jobID: UUID?
        /// The job's name when it was dismissed, for showing.
        public var job: String?

        public init(line: String, jobID: UUID? = nil, job: String? = nil) {
            self.line = line; self.jobID = jobID; self.job = job
        }
    }

    public let file: URL

    public init(file: URL = AppFolders.support.appendingPathComponent("not-snags.json")) {
        self.file = file
    }

    /// One entry as saved: an object, or (from an earlier Snag, which kept only the words) a string.
    private struct Saved: Decodable {
        var entry: Entry
        init(from decoder: Decoder) throws {
            if let line = try? decoder.singleValueContainer().decode(String.self) {
                entry = Entry(line: line)
            } else {
                entry = try Entry(from: decoder)
            }
        }
    }

    /// The list as it is on disk: each entry read on its own, so one bad one doesn't lose the rest.
    struct Read {
        var entries: [Entry] = []
        /// Some entries couldn't be read and were left out.
        var dropped = false
        /// The file was read but isn't a list Snag can read: damaged.
        var unreadable = false
        /// The file is there but couldn't be read just now (a drive, a permission). Not damaged: it is
        /// never saved over or moved aside for this.
        var cantReadNow = false
    }

    func read(contents: (URL) throws -> Data = { try Data(contentsOf: $0) }) -> Read {
        guard FileManager.default.fileExists(atPath: file.path) else { return Read() }
        guard let data = try? contents(file) else { return Read(cantReadNow: true) }
        guard let saved = try? JSONDecoder().decode([Lossy<Saved>].self, from: data) else { return Read(unreadable: true) }
        let entries = saved.compactMap(\.value?.entry)
        return Read(entries: entries, dropped: entries.count != saved.count)
    }

    /// The list couldn't be read just now, so nothing was saved over it.
    public struct CantReadNow: Error, LocalizedError, Equatable {
        public var errorDescription: String? {
            "Snag couldn't read its \"not a snag\" list just now, so it left the list as it is. Try again in a moment."
        }
    }

    /// At launch: a list that is damaged is kept aside (moved if none of it could be read; copied, and
    /// the readable part saved back, if some of it couldn't), so the owner can be told where it is.
    /// Returns where it was kept, or nil when there was nothing to do or it couldn't be done. One that
    /// can't be read just now is left alone.
    public func keepDamagedAside(contents: (URL) throws -> Data = { try Data(contentsOf: $0) }) -> URL? {
        let now = read(contents: contents)
        guard !now.cantReadNow else { return nil }
        if now.unreadable { return KeptAside.move(file) }
        guard now.dropped, let copy = KeptAside.copy(file) else { return nil }
        try? JSONEncoder().encode(now.entries).write(to: file, options: .atomic)
        return copy
    }

    /// What to tell the owner about a list kept aside at `place`.
    public static func keptAsideNotice(_ place: URL) -> String {
        "Some of your \"not a snag\" list couldn't be read. The file as it was is kept at \((place.path as NSString).abbreviatingWithTildeInPath)."
    }

    /// Every dismissal, oldest first. An earlier Snag kept only the words; those have no job.
    public func entries() -> [Entry] { read().entries }

    /// Every dismissal's words, whichever job it was on.
    public func load() -> [String] { entries().map(\.line) }

    /// What was dismissed on this job: all an inspection of it is reminded of.
    public func lines(forJob id: UUID) -> [String] {
        entries().filter { $0.jobID == id }.map(\.line)
    }

    /// Saves the whole list. A file that couldn't be read is moved aside first, and one with entries
    /// that couldn't be read is copied aside, so nothing on it is lost for good. Throws without saving
    /// if that can't be done.
    public func save(_ entries: [Entry]) throws {
        let now = read()
        guard !now.cantReadNow else { throw CantReadNow() }
        try KeptAside.prepare(file, unreadable: now.unreadable, dropped: now.dropped)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(entries).write(to: file, options: .atomic)
    }

    public func add(_ snag: Snag, jobID: UUID? = nil, job: String? = nil) throws {
        try add([(snag, jobID, job)])
    }

    /// Several at once, in one write. Returns the entries that weren't on the list already.
    @discardableResult
    public func add(_ snags: [(snag: Snag, jobID: UUID?, job: String?)]) throws -> [Entry] {
        try restore(snags.map { Entry(line: Self.line(for: $0.snag), jobID: $0.jobID, job: $0.job) })
    }

    /// The words a dismissal of this snag is kept as.
    public static func line(for snag: Snag) -> String { "\(snag.title): \(snag.detail)" }

    /// Put these entries on the list, in one write, leaving out any already there. Returns those added.
    @discardableResult
    public func restore(_ wanted: [Entry]) throws -> [Entry] {
        var all = entries()
        var added: [Entry] = []
        for entry in wanted {
            guard !all.contains(where: { $0.line == entry.line && $0.jobID == entry.jobID }) else { continue }
            all.append(entry)
            added.append(entry)
        }
        guard !added.isEmpty else { return [] }
        try save(all)
        return added
    }

    /// Take these entries off the list (each by its words and job), in one write. Returns those that
    /// were there.
    @discardableResult
    public func remove(_ unwanted: [Entry]) throws -> [Entry] {
        let all = entries()
        let gone = all.filter { entry in unwanted.contains { $0.line == entry.line && $0.jobID == entry.jobID } }
        guard !gone.isEmpty else { return [] }
        try save(all.filter { entry in !unwanted.contains { $0.line == entry.line && $0.jobID == entry.jobID } })
        return gone
    }

    /// Take one line off the list as it is on disk now, so anything added since the list was shown
    /// (from the main window, while Settings is open) isn't lost.
    public func forget(_ line: String) throws {
        try save(entries().filter { $0.line != line })
    }

    /// Take one line off one job's list (or the jobless ones), leaving the same words on other jobs.
    public func forget(_ line: String, jobID: UUID?) throws {
        try save(entries().filter { !($0.line == line && $0.jobID == jobID) })
    }

    /// Forget everything dismissed on one job, or everything from before jobs (`nil`).
    public func forgetAll(jobID: UUID?) throws {
        try save(entries().filter { $0.jobID != jobID })
    }

    /// The list as Settings shows it: by job, most recently added to first, with the jobless ones last.
    public static func grouped(_ entries: [Entry]) -> [(jobID: UUID?, name: String, lines: [String])] {
        var order: [UUID?] = []
        var groups: [UUID?: (name: String, lines: [String])] = [:]
        for entry in entries.reversed() {
            if groups[entry.jobID] == nil {
                order.append(entry.jobID)
                groups[entry.jobID] = (entry.jobID == nil ? "Earlier" : (entry.job ?? "A job"), [])
            }
            groups[entry.jobID]?.lines.append(entry.line)
        }
        let sorted = order.filter { $0 != nil } + order.filter { $0 == nil }
        return sorted.map { ($0, groups[$0]!.name, groups[$0]!.lines) }
    }
}

/// Turning dismissals into rules. One dismissal is about one element on one screen; a rule is the
/// lesson in several of them, which the owner approves before it joins what counts as a snag.
public enum Dismissals {
    public static let maxRules = 6
    /// The most dismissals sent to be summed up, newest kept.
    public static let maxSent = 80
    /// How an approved rule starts in the taste, so it reads as something to leave alone.
    public static let prefix = "- Leave alone: "

    public struct Proposal: Codable, Equatable, Sendable {
        public var rule: String
        /// How many of the dismissals it accounts for.
        public var covers: Int
    }

    struct Answer: Codable { var rules: [Proposal] }

    public static let schema = """
    {"type":"object","properties":{"rules":{"type":"array","items":{"type":"object","properties":{"rule":{"type":"string"},"covers":{"type":"integer"}},"required":["rule","covers"]}}},"required":["rules"]}
    """

    public static func prompt(lines: [String], taste: String) -> String {
        let list = lines.suffix(maxSent).map { "- \(JobSheet.oneLine($0))" }.joined(separator: "\n")
        return """
        An inspector lists visual faults ("snags") on app and website screens. Its owner dismissed the ones below as not snags. Find the general lessons in them: kinds of thing the inspector should stop raising, on any app.

        What the owner already tells the inspector counts as a snag:
        <taste>
        \(taste)
        </taste>

        Dismissed as not snags:
        <dismissed>
        \(list)
        </dismissed>

        Rules for your answer:
        - At most \(maxRules) rules. Fewer is better, and none is a fine answer.
        - A rule needs at least two dismissals behind it, unless one dismissal is plainly about a whole kind of thing.
        - Each rule names the kind of thing to leave alone, as a phrase that finishes the sentence "Leave alone: …". For example: "the layout inside an embedded product screenshot, which shows the product as captured". No "Don't", no "Ignore". General enough to apply to a different app; narrow enough that it can't hide real faults: "spacing" is far too wide.
        - A dismissal about one particular element on one screen, with no wider lesson, gets no rule.
        - Don't repeat or contradict anything in the owner's list above. Don't name the apps or sites.

        `rule`: the phrase alone, without "Leave alone:" or a leading dash. `covers`: how many of the dismissals it accounts for.
        """
    }

    /// One Claude Code call, words only, no tools.
    public static func ask(lines: [String], taste: String, model: String? = nil) async throws -> [Proposal] {
        let data = try await ClaudeCLI.run(prompt: prompt(lines: lines, taste: taste), schema: schema, tools: [],
                                           workingDirectory: FileManager.default.temporaryDirectory, model: model,
                                           name: "Snag: summing up dismissals")
        return tidy(try ClaudeCLI.decode(data, as: Answer.self).rules, taste: taste)
    }

    /// The model's rules on one line each, without blanks, repeats or ones the taste already has; at most `maxRules`.
    static func tidy(_ rules: [Proposal], taste: String) -> [Proposal] {
        var kept: [Proposal] = []
        for rule in rules {
            var words = JobSheet.oneLine(rule.rule)
            while let first = words.first, "-•* ".contains(first) { words.removeFirst() }
            if words.lowercased().hasPrefix("leave alone:") {
                words = String(words.dropFirst("leave alone:".count)).trimmingCharacters(in: .whitespaces)
            }
            guard !words.isEmpty, !taste.localizedCaseInsensitiveContains(words),
                  !kept.contains(where: { $0.rule.caseInsensitiveCompare(words) == .orderedSame }) else { continue }
            kept.append(Proposal(rule: words, covers: max(rule.covers, 0)))
        }
        return Array(kept.prefix(maxRules))
    }

    /// The taste with the approved rules added at the end.
    public static func adding(_ rules: [String], to taste: String) -> String {
        let lines = rules.map { JobSheet.oneLine($0) }.filter { !$0.isEmpty }.map { prefix + $0 }
        guard !lines.isEmpty else { return taste }
        return taste.trimmingCharacters(in: .whitespacesAndNewlines) + "\n" + lines.joined(separator: "\n")
    }
}

/// An app opened with `open` inherits the environment of whoever ran it. Opened from a coding agent's
/// session (by `Snag --mcp` waking the app, or by the agent itself), Snag carries that session's
/// markers, and the agent's host force-kills everything carrying them when the session ends: T3 Code
/// did exactly that to a running Snag, mid-round. So Snag is always started with a clean environment.
public enum AgentSession {
    static let prefixes = ["T3CODE_", "CLAUDE_CODE_", "CLAUDECODE", "CLAUDE_AGENT_", "ORCA_", "CODEX_", "AI_AGENT"]
    /// Passed to the clean copy so it never relaunches again, whatever it finds.
    public static let relaunchedFlag = "-relaunchedClean"

    public static func isMarked(_ environment: [String: String]) -> Bool {
        environment.keys.contains { key in prefixes.contains { key.hasPrefix($0) } }
    }

    /// True for the app itself (not `--mcp` or a command-line run, not a test launch) started inside
    /// an agent's session: it should start a clean copy of itself and go.
    public static func shouldRelaunch(environment: [String: String], arguments: [String], bundlePath: String) -> Bool {
        bundlePath.hasSuffix(".app") && arguments.count <= 1 && isMarked(environment)
            && environment[AppFolders.overrideVariable] == nil
    }

    /// How to open the app so it belongs to nobody's session: `open` run with an empty environment.
    public static func opening(_ bundlePath: String, relaunch: Bool = false) -> Process {
        let open = Process()
        open.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        open.arguments = relaunch ? ["-n", bundlePath, "--args", relaunchedFlag, "YES"] : ["-g", bundlePath]
        open.environment = [:]
        return open
    }
}

public enum AppFolders {
    /// Set this to a folder to keep a test launch's walk-round, "not a snag" list, taste, captures and
    /// hand-over there instead of in the owner's Application Support:
    /// `SNAG_SUPPORT_DIR=/tmp/snag-test build/Snag.app/Contents/MacOS/Snag`.
    public static let overrideVariable = "SNAG_SUPPORT_DIR"

    public static var support: URL { support(environment: ProcessInfo.processInfo.environment) }

    /// True when this launch keeps its data in a test folder (see `overrideVariable`).
    public static var isOverridden: Bool { overrideFolder(ProcessInfo.processInfo.environment) != nil }

    public static func support(environment: [String: String]) -> URL {
        if let folder = overrideFolder(environment) { return folder }
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
        return base.appendingPathComponent("Snag", isDirectory: true)
    }

    private static func overrideFolder(_ environment: [String: String]) -> URL? {
        guard let path = environment[overrideVariable]?.trimmingCharacters(in: .whitespaces), !path.isEmpty else { return nil }
        return URL(fileURLWithPath: (path as NSString).expandingTildeInPath, isDirectory: true).standardizedFileURL
    }

    public static var captures: URL { support.appendingPathComponent("captures", isDirectory: true) }
}
