import Foundation

/// What the owner says about one job's design: choices that are deliberate, and how things are meant
/// to look. The inspector sees pixels and can't know intent, so without these he raises what was meant
/// and an agent has to query it. They belong to the job, are written by the owner, and are only ever
/// changed by the owner: a file in the project is copied in when they ask, never followed, because a
/// fixing agent can edit the project and would be writing its own excuses.
public enum HouseRules {
    /// The most lines sent with an inspection. Kept short on purpose: a broad rule hides real faults
    /// (`Snag --rulings --run --house` is the check).
    public static let maxLines = 20
    static let maxLineLength = 300
    /// The most of a design document sent to be summed up.
    static let maxDocument = 60_000

    /// The lines an inspection is sent: one each, no bullets or blanks, the first `maxLines`.
    public static func lines(_ text: String?) -> [String] {
        Array(allLines(text).prefix(maxLines))
    }

    /// How many lines are written, including any beyond the limit.
    public static func count(_ text: String?) -> Int { allLines(text).count }

    private static func allLines(_ text: String?) -> [String] {
        (text ?? "").split(whereSeparator: \.isNewline).compactMap { raw in
            var line = raw.trimmingCharacters(in: .whitespaces)
            while let first = line.first, "-•*#> ".contains(first) { line.removeFirst() }
            line = line.trimmingCharacters(in: .whitespaces)
            guard !line.isEmpty else { return nil }
            return line.count > maxLineLength ? String(line.prefix(maxLineLength)) + "…" : line
        }
    }

    /// What is kept on the job: nil when nothing is written.
    public static func kept(_ text: String) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    // MARK: Bringing them in from a design document

    static let fileNames: Set<String> = ["design.md", "design-system.md", "design_system.md", "designsystem.md",
                                         "style-guide.md", "styleguide.md", "brand.md"]
    static let folders = ["", "docs", "doc", "design", ".github"]

    /// Design documents in a project, nearest the top first. Only looked for, never read, until the owner asks.
    public static func documents(in projectFolder: String?) -> [URL] {
        guard let projectFolder, !projectFolder.isEmpty else { return [] }
        let root = URL(fileURLWithPath: projectFolder, isDirectory: true)
        var found: [URL] = []
        for folder in folders {
            let place = folder.isEmpty ? root : root.appendingPathComponent(folder, isDirectory: true)
            let names = ((try? FileManager.default.contentsOfDirectory(atPath: place.path)) ?? []).sorted()
            found += names.filter { fileNames.contains($0.lowercased()) }.map { place.appendingPathComponent($0) }
        }
        return found
    }

    public enum Failure: LocalizedError, Equatable {
        case unreadable(String), empty(String)
        public var errorDescription: String? {
            switch self {
            case .unreadable(let name): "Couldn't read \(name) as text."
            case .empty(let name): "\(name) is empty."
            }
        }
    }

    struct Answer: Codable { var rules: [String] }

    public static let schema = """
    {"type":"object","properties":{"rules":{"type":"array","items":{"type":"string"}}},"required":["rules"]}
    """

    public static func prompt(document: String, existing: String) -> String {
        """
        An inspector looks at screenshots of one app or website and lists visual faults ("snags"). It sees pixels only and can't know what was intended. Below is the design document for that app. Pick out what the inspector needs so it stops raising things that are deliberate, and knows what the screens are meant to look like.

        <document>
        \(String(document.prefix(maxDocument)))
        </document>

        The owner has already told the inspector this about the app:
        <already>
        \(existing.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "(nothing yet)" : existing)
        </already>

        Rules for your answer:
        - At most \(maxLines) lines. Fewer is better, and none is a fine answer for a document with nothing visual in it.
        - First, deliberate choices that could look like a fault in a screenshot: an intended overlap, translucency, asymmetry, tight or loose spacing, an unusual colour use, sample content. Say what it is and that it is intended.
        - Then, how things are meant to look where it can be judged by eye: one corner style, one accent colour, alignment, which things match. Leave out exact pixel values, token names, code, file paths, process and anything that can't be seen in a screenshot.
        - Only what the document says. Don't infer, generalise or add good practice of your own.
        - Each line is one plain sentence, under 30 words, that stands by itself. No bullets, no headings.
        - Don't repeat what the owner has already said.
        """
    }

    /// The lines to add from a design document. A short one is taken as it is; a long one is summed up
    /// by one Claude Code call, words only, no tools. Nothing is kept until the owner saves.
    public static func importing(_ file: URL, existing: String, model: String? = nil,
                                 ask: (@Sendable (String, String?) async throws -> [String])? = nil) async throws -> [String] {
        let name = file.lastPathComponent
        guard let data = try? Data(contentsOf: file), let text = String(data: data, encoding: .utf8) else {
            throw Failure.unreadable(name)
        }
        guard count(text) > 0 else { throw Failure.empty(name) }
        if count(text) <= maxLines { return fresh(lines(text), existing: existing) }
        let asked = try await (ask ?? { prompt, model in
            let data = try await ClaudeCLI.run(prompt: prompt, schema: schema, tools: [],
                                               workingDirectory: FileManager.default.temporaryDirectory, model: model,
                                               name: "Snag: reading \(name)")
            return try ClaudeCLI.decode(data, as: Answer.self).rules
        })(prompt(document: text, existing: existing), model)
        return fresh(lines(asked.map { JobSheet.oneLine($0) }.joined(separator: "\n")), existing: existing)
    }

    /// Without repeats, or lines the owner already has.
    static func fresh(_ lines: [String], existing: String) -> [String] {
        let have = Set(allLines(existing).map { $0.lowercased() })
        var seen = Set<String>()
        return lines.filter { !have.contains($0.lowercased()) && seen.insert($0.lowercased()).inserted }
    }

    /// The owner's text with imported lines added at the end, one a line.
    public static func adding(_ lines: [String], to text: String) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !lines.isEmpty else { return trimmed }
        return (trimmed.isEmpty ? "" : trimmed + "\n") + lines.joined(separator: "\n")
    }
}
