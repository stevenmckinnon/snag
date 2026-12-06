import Foundation

/// The owner's own wording of what counts as a snag, if they've edited it.
public struct TasteStore: Sendable {
    public let file: URL

    public init(file: URL = AppFolders.support.appendingPathComponent("taste.md")) {
        self.file = file
    }

    /// Their version, or the built-in one when they haven't written any.
    public func load() -> String {
        guard let text = try? String(contentsOf: file, encoding: .utf8),
              !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return Rubric.defaultTaste }
        return text
    }

    public var isCustom: Bool { load() != Rubric.defaultTaste }

    /// Saving the built-in text, or nothing, goes back to the default.
    public func save(_ text: String) throws {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty || trimmed == Rubric.defaultTaste.trimmingCharacters(in: .whitespacesAndNewlines) {
            try? FileManager.default.removeItem(at: file)
            return
        }
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try text.write(to: file, atomically: true, encoding: .utf8)
    }
}

public extension NotSnagStore {
    func save(_ lines: [String]) throws {
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(lines).write(to: file, options: .atomic)
    }

    /// Take one line off the list as it is on disk now, so anything added since the list was shown
    /// (from the main window, while Settings is open) isn't lost.
    func forget(_ line: String) throws {
        try save(load().filter { $0 != line })
    }
}

/// The walk-round in progress, kept between launches.
public struct WalkRoundStore: Sendable {
    public let file: URL

    public init(file: URL = AppFolders.support.appendingPathComponent("walk-round.json")) {
        self.file = file
    }

    public func save(_ round: WalkRound) {
        guard !round.rooms.isEmpty else {
            try? FileManager.default.removeItem(at: file)
            return
        }
        guard let data = try? JSONEncoder().encode(round) else { return }
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: file, options: .atomic)
    }

    /// What came back from last time.
    public struct Restored: Equatable, Sendable {
        /// Nil when there was nothing to come back to.
        public var round: WalkRound?
        /// Screenshots that had gone, so their screens were left out.
        public var missing: [String] = []
        /// The saved file couldn't be read. It's been moved here, out of the way, rather than overwritten.
        public var keptAside: URL?
    }

    /// The saved walk-round, minus screenshots that have since gone. A screen that was mid-inspection
    /// when the app closed comes back as not inspected, so nothing is charged without being asked for.
    /// A file that can't be read (damaged, or from a Snag too different) is moved aside and Snag starts clean.
    public func restore(fileExists: (String) -> Bool = { FileManager.default.fileExists(atPath: $0) }) -> Restored {
        guard let data = try? Data(contentsOf: file) else { return Restored() }
        guard let decoded = try? JSONDecoder().decode(WalkRound.self, from: data), !decoded.rooms.isEmpty else {
            return Restored(keptAside: Self.moveAside(file))
        }
        let tidied = Self.tidy(decoded, fileExists: fileExists)
        return Restored(round: tidied.round.rooms.isEmpty ? nil : tidied.round, missing: tidied.missing)
    }

    /// A saved walk-round made fit to show: screens whose screenshots have gone are left out, and ones
    /// that were mid-inspection come back as not inspected.
    public static func tidy(_ saved: WalkRound, fileExists: (String) -> Bool) -> (round: WalkRound, missing: [String]) {
        var round = saved
        let missing = round.rooms.filter { !fileExists($0.imagePath) }.map(\.imagePath)
        round.rooms.removeAll { !fileExists($0.imagePath) }
        for index in round.rooms.indices where round.rooms[index].state == .waiting || round.rooms[index].state == .inspecting {
            round.rooms[index].state = .failed(WalkRoundStore.interrupted)
        }
        return (round, missing)
    }

    public func load(fileExists: (String) -> Bool = { FileManager.default.fileExists(atPath: $0) }) -> WalkRound? {
        restore(fileExists: fileExists).round
    }

    /// Move a file that can't be read out of the way, under a name that says so.
    static func moveAside(_ file: URL) -> URL? {
        let stamp = ISO8601DateFormatter().string(from: Date()).replacingOccurrences(of: ":", with: "-")
        let aside = file.deletingLastPathComponent()
            .appendingPathComponent("\(file.deletingPathExtension().lastPathComponent) unreadable \(stamp).json")
        do {
            try FileManager.default.moveItem(at: file, to: aside)
            return aside
        } catch {
            try? FileManager.default.removeItem(at: file)
            return nil
        }
    }

    public static let interrupted = "Snag closed before he got to this one."
}

/// Handing the job sheet to Claude Code in the owner's project, in a terminal they can watch.
///
/// The snags never become shell code: the sheet is written to its own file and reaches `claude` as one
/// argument, `"$(cat 'file')"`, which the shell doesn't expand further. Only the two paths go in the
/// script, single-quoted.
public enum Handoff {
    /// Quote a path for a POSIX shell.
    public static func quoted(_ text: String) -> String {
        "'" + text.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    public static func isFolder(_ path: String) -> Bool {
        var isDir: ObjCBool = false
        return FileManager.default.fileExists(atPath: path, isDirectory: &isDir) && isDir.boolValue
    }

    /// `claude` is where Snag found Claude Code. Its folder goes at the end of PATH, so the script finds
    /// it even when Terminal's PATH doesn't include it (or `claude` is only a shell alias there).
    public static func script(projectFolder: String, sheetFile: String, claude: String? = nil) -> String {
        func stop(_ message: String) -> String { "{ print -r -- \(quoted(message)); exit 1; }" }
        var lines = [
            "#!/bin/zsh -l",
            "# Written by Snag. Opens Claude Code in your project with the open snags as its first message.",
        ]
        if let claude {
            lines.append("path+=(\(quoted(URL(fileURLWithPath: claude).deletingLastPathComponent().path)))")
        }
        lines += [
            "[[ -d \(quoted(projectFolder)) ]] || " + stop("Snag: the project folder isn't there any more: \(projectFolder). Press Hand to Claude Code in Snag again and choose it."),
            "cd \(quoted(projectFolder)) || exit 1",
            "[[ -r \(quoted(sheetFile)) ]] || " + stop("Snag: the job sheet has gone. Press Hand to Claude Code in Snag again."),
            "whence -p claude >/dev/null || " + stop("Snag: Claude Code isn't installed, or Terminal can't find it. Install it, run claude once to sign in, then press Hand to Claude Code again."),
            "exec claude \"$(cat \(quoted(sheetFile)))\"",
            "",
        ]
        return lines.joined(separator: "\n")
    }

    public static func sheet(for round: WalkRound, job: String? = nil) -> String {
        JobSheet.markdown(for: round, job: job) + """


        Work through these in this project. Look at each screenshot before changing anything. Make the smallest change that fixes each snag, and tell me which ones you fixed and which you left, with the reason.
        """
    }

    /// Writes the job sheet and a double-clickable command file. Returns the command file.
    public static func prepare(round: WalkRound, job: String? = nil, projectFolder: String, claude: String? = nil, in folder: URL = AppFolders.support) throws -> URL {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let sheetFile = folder.appendingPathComponent("job-sheet.md")
        try sheet(for: round, job: job).write(to: sheetFile, atomically: true, encoding: .utf8)
        let command = folder.appendingPathComponent("Hand to Claude Code.command")
        try script(projectFolder: projectFolder, sheetFile: sheetFile.path, claude: claude).write(to: command, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: command.path)
        return command
    }
}
