import Foundation

/// What the inspector is told to look for, and what it has been told to leave alone.
public struct Rubric: Sendable {
    /// The owner's taste. Distilled from faults they've reported on their own apps.
    public var taste: String
    /// Snags the owner dismissed. Newest last.
    public var notSnags: [String]

    public init(taste: String = Rubric.defaultTaste, notSnags: [String] = []) {
        self.taste = taste; self.notSnags = notSnags
    }

    public static let maxSnagsPerRoom = 4
    /// Only the most recent dismissals go in the prompt, so it doesn't grow without end.
    public static let maxNotSnagsInPrompt = 40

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

    public static let schema = """
    {"type":"object","properties":{"screen":{"type":"string"},"snags":{"type":"array","items":{"type":"object","properties":{"title":{"type":"string"},"detail":{"type":"string"},"severity":{"type":"string","enum":["major","minor"]},"box":{"type":"object","properties":{"x":{"type":"number"},"y":{"type":"number"},"w":{"type":"number"},"h":{"type":"number"}},"required":["x","y","w","h"]}},"required":["title","detail","severity","box"]}}},"required":["screen","snags"]}
    """

    public func prompt(imagePath: String) -> String {
        var text = """
        You are a snagging inspector for app interfaces. A snag is a visible fault in a finished screen, the kind an owner with a sharp eye would send back.

        Read the screenshot at \(imagePath) and inspect it. Look at nothing else.

        What this owner counts as a snag:
        \(taste)

        Rules:
        - Report only what is visibly wrong in this image. No feature ideas, no opinions on the copy, nothing about demo content.
        - Photos, video frames, posters and artwork shown inside the interface are content, not interface. Don't snag what is in them (a line, a pattern, a timecode, colours in the picture); do snag how the interface frames, crops or covers them.
        - The screenshot may stop part-way down a page. Something cut by the very bottom edge of the image is the end of the capture, not a snag.
        - At most \(Rubric.maxSnagsPerRoom) snags, most noticeable first. Fewer is better. If the screen is fine, return an empty list; a clean screen is a normal result.
        - Each snag names the element and says what is wrong with it.
        - `title`: under 8 words. `detail`: one or two plain sentences.
        - `severity`: "major" if it would hold up a release, otherwise "minor".
        - `box`: the faulty region as fractions of the image's width and height, origin top-left.
        - `screen`: the device and screen in a few words, e.g. "iPad, Live TV channel grid".
        """
        let recent = notSnags.suffix(Rubric.maxNotSnagsInPrompt)
        if !recent.isEmpty {
            text += "\n\nThe owner has already said these are not snags. Don't raise them, or anything of the same kind:\n"
            text += recent.map { "- \($0)" }.joined(separator: "\n")
        }
        return text
    }
}

/// The owner's "not a snag" list, kept between walk-rounds.
public struct NotSnagStore: Sendable {
    public let file: URL

    public init(file: URL = AppFolders.support.appendingPathComponent("not-snags.json")) {
        self.file = file
    }

    public func load() -> [String] {
        guard let data = try? Data(contentsOf: file) else { return [] }
        return (try? JSONDecoder().decode([String].self, from: data)) ?? []
    }

    public func add(_ snag: Snag) throws {
        var all = load()
        let line = "\(snag.title): \(snag.detail)"
        guard !all.contains(line) else { return }
        all.append(line)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(all).write(to: file, options: .atomic)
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
