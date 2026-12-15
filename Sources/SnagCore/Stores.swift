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

    /// A saved walk-round made fit to show: ones that were mid-inspection come back as not inspected.
    /// Screens whose screenshots aren't there are listed but kept, with their snags: the file may be on
    /// a drive or a cloud folder that isn't there just now. Nothing is inspected without its file.
    public static func tidy(_ saved: WalkRound, fileExists: (String) -> Bool) -> (round: WalkRound, missing: [String]) {
        var round = saved
        let missing = round.rooms.filter { !fileExists($0.imagePath) }.map(\.imagePath)
        // A screen the owner held back stays held, and isn't started by the relaunch either.
        for index in round.rooms.indices where (round.rooms[index].state == .waiting && !round.rooms[index].held) || round.rooms[index].state == .inspecting {
            round.rooms[index].state = .failed(WalkRoundStore.interrupted)
        }
        return (round, missing)
    }

    public func load(fileExists: (String) -> Bool = { FileManager.default.fileExists(atPath: $0) }) -> WalkRound? {
        restore(fileExists: fileExists).round
    }

    /// Move a file that can't be read out of the way, under a name that says so. Nil if it couldn't be
    /// moved, in which case it is left where it is.
    static func moveAside(_ file: URL) -> URL? {
        KeptAside.move(file)
    }

    public static let interrupted = "Snag closed before he got to this one."
}

/// Copies of saved files kept beside them before they are saved over: the whole file, as it was, when
/// it couldn't be read, or when parts of it couldn't be and would be lost by the next save.
public enum KeptAside {
    /// "jobs unreadable 2026-12-15T10-00-00Z.json" beside `file`, with " 2", " 3"… added rather than
    /// ever using the name of a copy kept before.
    public static func name(for file: URL, label: String, now: Date = Date()) -> URL {
        let stamp = ISO8601DateFormatter().string(from: now).replacingOccurrences(of: ":", with: "-")
        let ext = file.pathExtension.isEmpty ? "json" : file.pathExtension
        return free(file.deletingLastPathComponent()
            .appendingPathComponent("\(file.deletingPathExtension().lastPathComponent) \(label) \(stamp).\(ext)"))
    }

    /// `wanted`, or the same with " 2", " 3"… before the extension if there's already a file by that name.
    public static func free(_ wanted: URL) -> URL {
        let fm = FileManager.default
        guard fm.fileExists(atPath: wanted.path) else { return wanted }
        let base = wanted.deletingPathExtension().lastPathComponent, ext = wanted.pathExtension
        var number = 2
        while true {
            let next = wanted.deletingLastPathComponent().appendingPathComponent(ext.isEmpty ? "\(base) \(number)" : "\(base) \(number).\(ext)")
            if !fm.fileExists(atPath: next.path) { return next }
            number += 1
        }
    }

    /// Move the file aside, for one that can't be read at all. Nil, leaving it where it is, if it couldn't be.
    public static func move(_ file: URL, label: String = "unreadable") -> URL? {
        let aside = name(for: file, label: label)
        do {
            try FileManager.default.moveItem(at: file, to: aside)
            return aside
        } catch {
            return nil
        }
    }

    /// Copy the file aside, for one that was only partly read. Nil if it couldn't be.
    public static func copy(_ file: URL, label: String = "as it was") -> URL? {
        let aside = name(for: file, label: label)
        do {
            try FileManager.default.copyItem(at: file, to: aside)
            return aside
        } catch {
            return nil
        }
    }

    /// Make it safe to save a whole list over `file`: one that couldn't be read is moved aside, and one
    /// that lost entries when read is copied aside. Throws, so nothing is saved over it, if that fails.
    static func prepare(_ file: URL, unreadable: Bool, dropped: Bool) throws {
        guard unreadable || dropped, FileManager.default.fileExists(atPath: file.path) else { return }
        let kept = unreadable ? move(file) : copy(file)
        guard kept != nil else { throw Problem(file: file) }
    }

    public struct Problem: Error, LocalizedError, Equatable {
        public var file: URL
        public var errorDescription: String? {
            "Couldn't set \(file.lastPathComponent) aside before saving over it, so it was left as it is."
        }
    }
}

/// One copy of Snag at a time on one support folder, so two never save over each other's jobs. A lock
/// on a file in the folder, held while the app runs and let go by the system when it quits or crashes.
/// A test launch with its own `SNAG_SUPPORT_DIR` has its own. `Snag --mcp` and the dev commands never
/// take it.
public final class InstanceLock: @unchecked Sendable {
    public enum Outcome {
        case acquired(InstanceLock)
        /// Another copy has it. Its process id, if it wrote one.
        case held(by: pid_t?)
        /// The lock file couldn't be made. Better to run than to refuse to start.
        case unavailable
    }

    public let file: URL
    private var descriptor: Int32

    private init(file: URL, descriptor: Int32) {
        self.file = file; self.descriptor = descriptor
    }

    public static func file(in folder: URL) -> URL { folder.appendingPathComponent("Snag.lock") }

    /// Posted, with the support folder's path as its object, by a second copy that found the lock held:
    /// the copy holding it comes forward.
    public static let comeForward = Notification.Name("Snag.comeForward")

    /// Take the lock, trying for up to `wait` seconds: a copy that is quitting (an update, a reopen)
    /// lets go of it a moment later.
    /// `tryLock` takes the lock without waiting: 0 when taken, or the error (for tests).
    public static func acquire(in folder: URL, wait: TimeInterval = 0, pid: pid_t = getpid(),
                               tryLock: (Int32) -> Int32 = { flock($0, LOCK_EX | LOCK_NB) == 0 ? 0 : errno }) -> Outcome {
        let file = file(in: folder)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        // Close-on-exec: Claude Code and anything else Snag starts must not carry the lock on after it.
        let fd = open(file.path, O_RDWR | O_CREAT | O_CLOEXEC, 0o644)
        guard fd >= 0 else { return .unavailable }
        let deadline = Date().addingTimeInterval(wait)
        while true {
            let failure = tryLock(fd)
            if failure == 0 {
                let text = Data("\(pid)\n".utf8)
                _ = ftruncate(fd, 0)
                _ = text.withUnsafeBytes { pwrite(fd, $0.baseAddress, text.count, 0) }
                return .acquired(InstanceLock(file: file, descriptor: fd))
            }
            // Only "someone else has it" means held. A volume that can't lock at all must not stop
            // Snag opening.
            guard failure == EWOULDBLOCK else {
                close(fd)
                return .unavailable
            }
            guard Date() < deadline else { break }
            usleep(100_000)
        }
        close(fd)
        return .held(by: holder(in: folder))
    }

    /// The process id the copy holding the lock wrote.
    public static func holder(in folder: URL) -> pid_t? {
        guard let text = try? String(contentsOf: file(in: folder), encoding: .utf8) else { return nil }
        return pid_t(text.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    public func release() {
        guard descriptor >= 0 else { return }
        flock(descriptor, LOCK_UN)
        close(descriptor)
        descriptor = -1
    }

    deinit { release() }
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

    /// The job sheet (which already asks which were fixed and which left) and how to go about it.
    public static func sheet(for round: WalkRound, job: String? = nil, houseRules: String? = nil) -> String {
        JobSheet.markdown(for: round, job: job, houseRules: houseRules) + """


        Work through these in this project. Look at each screenshot before changing anything. Make the smallest change that fixes each snag.
        """
    }

    /// Writes the job sheet and a double-clickable command file. Returns the command file.
    public static func prepare(round: WalkRound, job: String? = nil, houseRules: String? = nil, projectFolder: String, claude: String? = nil,
                               in folder: URL = AppFolders.support) throws -> URL {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let sheetFile = folder.appendingPathComponent("job-sheet.md")
        try sheet(for: round, job: job, houseRules: houseRules).write(to: sheetFile, atomically: true, encoding: .utf8)
        let command = folder.appendingPathComponent("Hand to Claude Code.command")
        try script(projectFolder: projectFolder, sheetFile: sheetFile.path, claude: claude).write(to: command, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: command.path)
        return command
    }
}

// MARK: The owner's rulings, reversible

/// One snag as it was (or is) at a moment, with the screen it is on.
public struct SnagSnapshot: Equatable, Sendable {
    public var room: Room.ID
    public var snag: Snag
    public init(room: Room.ID, snag: Snag) { self.room = room; self.snag = snag }
}

/// What one ruling changed on the walk-round, before anything is written to the owner's lists.
public struct RulingResult: Sendable {
    public var found = 0
    public var before: [SnagSnapshot] = []
    public var after: [SnagSnapshot] = []
    /// For the scorecard.
    public var decisions: [RulingStore.Decision] = []
    /// Reopened: their earlier ruling no longer stands.
    public var reopened: [Snag.ID] = []
    /// To go on the "not a snag" list.
    public var dismissed: [(snag: Snag, jobID: UUID?, job: String?)] = []
    /// A "not a snag" on his sample screen, which teaches him nothing.
    public var onSample = false
    /// Snags the owner wrote in and has now dismissed themselves: their "he missed one" record goes.
    public var withdrawn: [Snag.ID] = []
}

public extension WalkRound {
    /// The owner's ruling on these snags. Reopening one an agent queried ("Still a snag") keeps the
    /// agent's reason as `overruled`, so the agent hears the owner has ruled; reopening clears what an
    /// agent said otherwise. Fixing or dismissing clears what the agent was told. Nothing on his
    /// sample screen is learned from.
    mutating func rule(_ picks: [(room: Room.ID, snag: Snag.ID)], as status: SnagStatus, jobID: Job.ID, jobName: String,
                       isSample: (Room) -> Bool = { _ in false }) -> RulingResult {
        var result = RulingResult()
        for (roomID, snagID) in picks {
            guard let r = rooms.firstIndex(where: { $0.id == roomID }),
                  let s = rooms[r].snags.firstIndex(where: { $0.id == snagID }) else { continue }
            // Twice in one ruling counts once.
            guard !result.before.contains(where: { $0.snag.id == snagID }) else { continue }
            result.found += 1
            let was = rooms[r].snags[s]
            result.before.append(SnagSnapshot(room: roomID, snag: was))
            rooms[r].snags[s].status = status
            switch status {
            case .open:
                if was.isQueried { rooms[r].snags[s].overruled = was.query }
                rooms[r].snags[s].claim = nil
                rooms[r].snags[s].query = nil
            case .fixed, .notASnag:
                rooms[r].snags[s].tidyNotes()
            }
            let room = rooms[r], snag = room.snags[s]
            result.after.append(SnagSnapshot(room: roomID, snag: snag))
            // One the owner wrote in: he never raised it, so nothing about it is learned or kept as
            // his. Its record as one he missed stands, unless the owner now says it isn't a snag.
            if snag.raisedByOwner {
                if status == .notASnag { result.withdrawn.append(snagID) }
                // Put back after the owner dismissed it: it is one he missed again.
                if status == .open, was.status == .notASnag, !isSample(room) {
                    result.decisions.append(.init(snag, on: room, job: jobName, verdict: .missed, by: .owner))
                }
                continue
            }
            guard !isSample(room) else {
                if status == .notASnag { result.onSample = true }
                continue
            }
            switch status {
            case .fixed: result.decisions.append(.init(snag, on: room, job: jobName, verdict: .real, by: .owner))
            case .notASnag:
                result.decisions.append(.init(snag, on: room, job: jobName, verdict: .notASnag, by: .owner))
                result.dismissed.append((snag, jobID, jobName))
            case .open: result.reopened.append(snagID)
            }
        }
        if status == .open, result.found > 0 { signOff = nil }
        return result
    }
}

/// Everything one ruling did, kept so it can be undone and done again: the snags before and after,
/// the sign-off, what went on or came off the "not a snag" list, and the scorecard's records.
public struct RulingRecord: Sendable {
    public var job: Job.ID
    public var before: [SnagSnapshot]
    public var after: [SnagSnapshot]
    public var signOffBefore: SignOff?
    public var signOffAfter: SignOff?
    public var signedOffBefore: Date? { signOffBefore?.at }
    public var signedOffAfter: Date? { signOffAfter?.at }
    public var dismissalsAdded: [NotSnagStore.Entry]
    public var dismissalsForgotten: [NotSnagStore.Entry]
    public var rulingsBefore: [Ruling]
    public var rulingsAfter: [Ruling]

    public var snagIDs: Set<UUID> { Set(before.map(\.snag.id)) }

    /// Write a ruling made on the walk-round to the owner's lists, and keep what it did. `forgetting`
    /// are dismissals the ruling takes off the list (putting a snag back). A failure to save the
    /// "not a snag" list is handed back: the owner should hear of it. The scorecard's records fail quietly.
    public static func commit(_ result: RulingResult, job: Job.ID, signedOffBefore: Date?, signedOffAfter: Date?,
                              notSnags: NotSnagStore, rulings: RulingStore,
                              forgetting: [NotSnagStore.Entry] = []) -> (record: RulingRecord, problem: Error?) {
        commit(result, job: job, signOffBefore: signedOffBefore.map { SignOff(at: $0) }, signOffAfter: signedOffAfter.map { SignOff(at: $0) },
               notSnags: notSnags, rulings: rulings, forgetting: forgetting)
    }

    /// The same, keeping the whole sign-off record (its counts) to put back on undo.
    public static func commit(_ result: RulingResult, job: Job.ID, signOffBefore: SignOff?, signOffAfter: SignOff?,
                              notSnags: NotSnagStore, rulings: RulingStore,
                              forgetting: [NotSnagStore.Entry] = []) -> (record: RulingRecord, problem: Error?) {
        let ids = Set(result.before.map(\.snag.id))
        let rulingsBefore = rulings.load().filter { ids.contains($0.id) }
        if !result.decisions.isEmpty { _ = try? rulings.record(result.decisions) }
        (result.reopened + result.withdrawn).forEach { rulings.forget($0) }
        var problem: Error?
        var added: [NotSnagStore.Entry] = []
        var forgotten: [NotSnagStore.Entry] = []
        do {
            if !result.dismissed.isEmpty { added = try notSnags.add(result.dismissed) }
            if !forgetting.isEmpty { forgotten = try notSnags.remove(forgetting) }
        } catch {
            problem = error
        }
        let rulingsAfter = rulings.load().filter { ids.contains($0.id) }
        return (RulingRecord(job: job, before: result.before, after: result.after, signOffBefore: signOffBefore,
                             signOffAfter: signOffAfter, dismissalsAdded: added, dismissalsForgotten: forgotten,
                             rulingsBefore: rulingsBefore, rulingsAfter: rulingsAfter), problem)
    }

    /// Put everything back as it was before the ruling. Returns how many snags were found to put back.
    @discardableResult
    public func undo(_ book: inout JobBook, notSnags: NotSnagStore, rulings: RulingStore) throws -> Int {
        let found = book.put(before)
        book.setSignOff(signOffBefore, for: job)
        rulings.replace(snagIDs, with: rulingsBefore)
        if !dismissalsAdded.isEmpty { _ = try notSnags.remove(dismissalsAdded) }
        if !dismissalsForgotten.isEmpty { try notSnags.restore(dismissalsForgotten) }
        return found
    }

    /// Make the ruling again, after an undo.
    @discardableResult
    public func redo(_ book: inout JobBook, notSnags: NotSnagStore, rulings: RulingStore) throws -> Int {
        let found = book.put(after)
        book.setSignOff(signOffAfter, for: job)
        rulings.replace(snagIDs, with: rulingsAfter)
        if !dismissalsForgotten.isEmpty { _ = try notSnags.remove(dismissalsForgotten) }
        if !dismissalsAdded.isEmpty { try notSnags.restore(dismissalsAdded) }
        return found
    }
}

public extension RulingStore {
    /// Set the records of these snags to exactly `records`: any there now are forgotten, and these
    /// written back with their own dates. The screenshot each one points at is already kept.
    func replace(_ ids: Set<UUID>, with records: [Ruling]) {
        try? set(ids, to: records)
    }
}

// MARK: Agents' allowance across every job

public extension AgentWork {
    /// However many jobs an agent names, it may have him inspect no more than this many screens in
    /// all before the owner allows more: three jobs' worth.
    static func totalLimit(perJob limit: Int) -> Int { limit * 3 }

    /// Screens an agent has had inspected across every job since the owner last allowed more on each.
    static func totalUsed(in book: JobBook) -> Int { book.jobs.reduce(0) { $0 + max($1.agentScreens, 0) } }

    /// How many more screens an agent may have inspected on this job (nil: a job not made yet), the
    /// lower of what's left on the job and what's left across every job. A refusal, with what to tell
    /// the agent, when that is none.
    static func allowance(job id: Job.ID?, in book: JobBook, limit: Int) -> Result<Int, Refusal> {
        let used = id.flatMap { book.job($0)?.agentScreens } ?? 0
        let onJob = max(0, limit - used)
        let overall = max(0, totalLimit(perJob: limit) - totalUsed(in: book))
        if onJob == 0 {
            return .failure(Refusal(overLimit(limit, job: id.flatMap { book.job($0)?.displayName } ?? Job.unnamed)))
        }
        if overall == 0 { return .failure(Refusal(overTotal(limit))) }
        return .success(min(onJob, overall))
    }

    static func overTotal(_ limit: Int) -> String {
        let total = totalLimit(perJob: limit)
        return "He has inspected \(total) screens across all jobs at an agent's request, which is as many as the owner allows in all, whatever the job is called. Each one is a paid call on their account. Stop here and tell the owner: \"Allow more\" on a job's snag list in Snag lets you carry on with that job."
    }
}
