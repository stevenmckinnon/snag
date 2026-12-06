import Foundation

/// One app or site he's snagging: its own screens and snag list, and the project its fixes go to.
public struct Job: Codable, Equatable, Identifiable, Sendable {
    public var id: UUID
    /// Empty until it has one: a job the owner opened and hasn't used yet.
    public var name: String
    /// Where its screens come from ("app:Bin Man", "site:steve.mn"), so the next screen from the same
    /// place lands here by itself. Nil for a job the owner named, or one only fed by hand.
    public var source: String?
    /// Where "Hand to Claude Code" opens for this job. Asked for the first time it's handed over.
    public var projectFolder: String?
    /// Where this site runs on the owner's Mac ("localhost:3000"). A look again loads a web capture's
    /// page from here, because a fix shows there long before it is live. Asked for the first time.
    public var localAddress: String?
    /// Screens he has inspected or looked at again because an agent asked, since the owner last
    /// allowed more. Each is a paid call the owner didn't press a button for, so it is capped.
    public var agentScreens: Int = 0
    /// What the owner says about this job's design, sent with its inspections (see `HouseRules`).
    /// Only the owner writes it: nothing an agent can reach changes it.
    public var houseRules: String?
    public var round: WalkRound

    public init(id: UUID = UUID(), name: String = "", source: String? = nil, projectFolder: String? = nil,
                localAddress: String? = nil, round: WalkRound = WalkRound()) {
        self.id = id; self.name = name; self.source = source; self.projectFolder = projectFolder
        self.localAddress = localAddress; self.round = round
    }

    enum CodingKeys: String, CodingKey { case id, name, source, projectFolder, localAddress, agentScreens, houseRules, round }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = (try? c.decode(UUID.self, forKey: .id)) ?? UUID()
        name = (try? c.decode(String.self, forKey: .name)) ?? ""
        source = (try? c.decodeIfPresent(String.self, forKey: .source)) ?? nil
        projectFolder = (try? c.decodeIfPresent(String.self, forKey: .projectFolder)) ?? nil
        localAddress = (try? c.decodeIfPresent(String.self, forKey: .localAddress)) ?? nil
        agentScreens = (try? c.decodeIfPresent(Int.self, forKey: .agentScreens)) ?? 0
        houseRules = (try? c.decodeIfPresent(String.self, forKey: .houseRules)) ?? nil
        round = (try? c.decode(WalkRound.self, forKey: .round)) ?? WalkRound()
    }

    public static let unnamed = "New job"

    public var displayName: String { name.isEmpty ? Job.unnamed : name }

    /// Opened and never used: no name, no source, no screens. Not worth keeping once it's left.
    public var isBlank: Bool { name.isEmpty && source == nil && round.rooms.isEmpty }
}

/// Every job, and which one is open in the window. There is always one open, even if it's blank.
public struct JobBook: Codable, Equatable, Sendable {
    public private(set) var jobs: [Job]
    public private(set) var openID: Job.ID

    public init() {
        let first = Job()
        jobs = [first]
        openID = first.id
    }

    public init(jobs: [Job], open: Job.ID? = nil) {
        self.jobs = jobs
        openID = open ?? jobs.first?.id ?? UUID()
        mend()
    }

    enum CodingKeys: String, CodingKey { case jobs, openID }

    /// Forgiving: a job that can't be read is left out rather than losing the others.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        jobs = ((try? c.decode([Lossy<Job>].self, forKey: .jobs)) ?? []).compactMap(\.value)
        openID = (try? c.decode(UUID.self, forKey: .openID)) ?? UUID()
        mend()
    }

    /// Always at least one job, no two with the same id, and the open one is one of them.
    private mutating func mend() {
        var seen = Set<Job.ID>()
        jobs = jobs.filter { seen.insert($0.id).inserted }
        if jobs.isEmpty { jobs = [Job()] }
        if !jobs.contains(where: { $0.id == openID }) { openID = jobs[0].id }
    }

    private var openIndex: Int { jobs.firstIndex { $0.id == openID } ?? 0 }

    public var open: Job {
        get { jobs[openIndex] }
        set {
            var job = newValue
            job.id = openID
            jobs[openIndex] = job
        }
    }

    public func job(_ id: Job.ID) -> Job? { jobs.first { $0.id == id } }

    /// Blank jobs that have been left behind are dropped, so the list is only jobs with something in them.
    private mutating func dropBlanks() {
        jobs.removeAll { $0.isBlank && $0.id != openID }
    }

    /// False when there's no such job.
    @discardableResult
    public mutating func open(_ id: Job.ID) -> Bool {
        guard jobs.contains(where: { $0.id == id }) else { return false }
        openID = id
        dropBlanks()
        return true
    }

    /// A fresh job, opened. If the open one is still blank, that is the fresh one.
    @discardableResult
    public mutating func openNew() -> Job.ID {
        if open.isBlank { return openID }
        let job = Job()
        jobs.append(job)
        openID = job.id
        dropBlanks()
        return job.id
    }

    /// Open the job screens from `source` belong to, making it if this is the first of them. A blank
    /// open job becomes it, rather than leaving an empty one behind.
    @discardableResult
    public mutating func open(source: String, name: String) -> Job.ID {
        if let found = jobs.first(where: { $0.source == source }) {
            open(found.id)
            return found.id
        }
        // A job the owner named the same, or one sorted out from before jobs existed: it's the same job.
        if let index = jobs.firstIndex(where: { $0.source == nil && !$0.name.isEmpty && Self.same($0.name, name) }) {
            jobs[index].source = source
            open(jobs[index].id)
            return jobs[index].id
        }
        return take(Job(name: uniqueName(name), source: source))
    }

    /// Open the job with this name, making it if there isn't one. For windows whose app says nothing
    /// about whose screens they are (a browser, the Simulator), where the owner is asked.
    @discardableResult
    public mutating func open(named name: String) -> Job.ID {
        let wanted = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if let found = jobs.first(where: { !$0.name.isEmpty && Self.same($0.name, wanted) }) {
            open(found.id)
            return found.id
        }
        return take(Job(name: wanted))
    }

    private mutating func take(_ job: Job) -> Job.ID {
        if open.isBlank {
            var adopted = job
            adopted.id = openID
            jobs[openIndex] = adopted
            return openID
        }
        jobs.append(job)
        openID = job.id
        dropBlanks()
        return job.id
    }

    private static func same(_ a: String, _ b: String) -> Bool {
        a.compare(b, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame
    }

    /// `name`, or "name 2" and so on if another job already has it.
    public func uniqueName(_ name: String, besides id: Job.ID? = nil) -> String {
        let taken = jobs.filter { $0.id != id }.map(\.name)
        guard taken.contains(where: { Self.same($0, name) }) else { return name }
        var n = 2
        while taken.contains(where: { Self.same($0, "\(name) \(n)") }) { n += 1 }
        return "\(name) \(n)"
    }

    /// False when the name is empty or there's no such job.
    @discardableResult
    public mutating func rename(_ id: Job.ID, to name: String) -> Bool {
        let wanted = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !wanted.isEmpty, let index = jobs.firstIndex(where: { $0.id == id }) else { return false }
        jobs[index].name = uniqueName(wanted, besides: id)
        return true
    }

    public mutating func setProjectFolder(_ folder: String?, for id: Job.ID) {
        guard let index = jobs.firstIndex(where: { $0.id == id }) else { return }
        jobs[index].projectFolder = folder
    }

    public mutating func setLocalAddress(_ address: String?, for id: Job.ID) {
        guard let index = jobs.firstIndex(where: { $0.id == id }) else { return }
        jobs[index].localAddress = address
    }

    public mutating func setHouseRules(_ text: String, for id: Job.ID) {
        guard let index = jobs.firstIndex(where: { $0.id == id }) else { return }
        jobs[index].houseRules = HouseRules.kept(text)
    }

    // MARK: Work an agent asked for, on a job that needn't be the open one

    /// The job this site's screens belong on, made if there isn't one, without opening it: the owner
    /// may be looking at something else.
    @discardableResult
    public mutating func ensureJob(source: String?, name: String) -> Job.ID {
        if let source, let found = jobs.first(where: { $0.source == source }) { return found.id }
        if let index = jobs.firstIndex(where: { !$0.name.isEmpty && Self.same($0.name, name) }) {
            if jobs[index].source == nil, let source { jobs[index].source = source }
            return jobs[index].id
        }
        let job = Job(name: uniqueName(name), source: source)
        if open.isBlank {
            var adopted = job
            adopted.id = openID
            jobs[openIndex] = adopted
            return openID
        }
        jobs.append(job)
        return job.id
    }

    /// Put new screens on a job, taking the place of earlier captures of the same page.
    public mutating func add(_ rooms: [Room], to id: Job.ID, replacing old: Set<Room.ID> = []) {
        guard let index = jobs.firstIndex(where: { $0.id == id }) else { return }
        jobs[index].round.rooms.removeAll { old.contains($0.id) }
        jobs[index].round.rooms += rooms
        if !rooms.isEmpty { jobs[index].round.signedOffAt = nil }
    }

    public mutating func noteAgentScreens(_ count: Int, for id: Job.ID) {
        guard let index = jobs.firstIndex(where: { $0.id == id }) else { return }
        jobs[index].agentScreens += max(0, count)
    }

    /// The owner says an agent may have him inspect this job's screens again, up to the limit.
    public mutating func allowAgentScreens(for id: Job.ID) {
        guard let index = jobs.firstIndex(where: { $0.id == id }) else { return }
        jobs[index].agentScreens = 0
    }

    public func jobID(forRoom id: Room.ID) -> Job.ID? {
        jobs.first { $0.round.rooms.contains { $0.id == id } }?.id
    }

    /// Take a job away. If it was the open one, the one before it opens (or a blank one, if it was the last).
    public mutating func remove(_ id: Job.ID) {
        guard let index = jobs.firstIndex(where: { $0.id == id }) else { return }
        jobs.remove(at: index)
        if jobs.isEmpty { jobs = [Job()] }
        if openID == id { openID = jobs[max(0, min(index, jobs.count) - 1)].id }
    }

    // MARK: Screens, whichever job they're on

    /// He may still be looking at a screen when the owner opens another job: the answer goes to the
    /// screen it was for, wherever that is. False when the screen has gone.
    @discardableResult
    public mutating func updateRoom(_ id: Room.ID, _ change: (inout Room) -> Void) -> Bool {
        for j in jobs.indices {
            if let r = jobs[j].round.rooms.firstIndex(where: { $0.id == id }) {
                change(&jobs[j].round.rooms[r])
                return true
            }
        }
        return false
    }

    /// The name of the job a screen is on. Empty for a job nobody has named, or a screen that has gone.
    public func jobName(forRoom id: Room.ID) -> String {
        jobs.first { $0.round.rooms.contains { $0.id == id } }?.name ?? ""
    }

    public func room(_ id: Room.ID) -> Room? {
        for job in jobs {
            if let room = job.round.rooms.first(where: { $0.id == id }) { return room }
        }
        return nil
    }

    /// The next screen nobody has started on, marked as being looked at. The open job's go first.
    public mutating func claimNextWaiting() -> (id: Room.ID, path: String, job: String, jobID: Job.ID)? {
        for j in [openIndex] + jobs.indices.filter({ $0 != openIndex }) {
            if let r = jobs[j].round.rooms.firstIndex(where: { $0.state == .waiting }) {
                jobs[j].round.rooms[r].state = .inspecting
                return (jobs[j].round.rooms[r].id, jobs[j].round.rooms[r].imagePath, jobs[j].name, jobs[j].id)
            }
        }
        return nil
    }

    public var hasWaiting: Bool { jobs.contains { $0.round.rooms.contains { $0.state == .waiting } } }

    /// Every screen still waiting, on any job, gets this message instead of a doomed call.
    public mutating func failWaiting(_ message: String) {
        for j in jobs.indices {
            for r in jobs[j].round.rooms.indices where jobs[j].round.rooms[r].state == .waiting {
                jobs[j].round.rooms[r].state = .failed(message)
            }
        }
    }

    /// The calls in flight were stopped: their screens go back in the queue.
    public mutating func requeueInspecting() {
        for j in jobs.indices {
            for r in jobs[j].round.rooms.indices where jobs[j].round.rooms[r].state == .inspecting {
                jobs[j].round.rooms[r].state = .waiting
            }
        }
    }
}

/// Working out which job a screen belongs to from where it came from.
public enum JobSource {
    public static func app(_ name: String) -> String { "app:\(name)" }
    public static func site(_ host: String) -> String { "site:\(host.lowercased())" }

    /// Apps that show other people's screens: the app's name says nothing about which job it is.
    static let carriers: Set<String> = [
        "simulator", "safari", "safari technology preview", "google chrome", "google chrome canary", "chromium",
        "arc", "dia", "firefox", "firefox developer edition", "microsoft edge", "brave browser", "opera", "vivaldi",
        "orion", "zen", "zen browser", "aside", "duckduckgo", "android emulator", "qemu-system-aarch64", "xcode",
    ]

    /// True when the owner has to say which job a window of this app is for.
    public static func needsAsking(app: String) -> Bool {
        carriers.contains(app.lowercased())
    }

    /// What to offer when asking: a job already named in the window's title, else the open job (most
    /// likely the same thing again), else the window's title.
    public static func suggestion(app: String, title: String?, jobs: [String], open: String?) -> String {
        let title = (title ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let named = jobs.filter { !$0.isEmpty && title.range(of: $0, options: [.caseInsensitive, .diacriticInsensitive]) != nil }
        if let best = named.max(by: { $0.count < $1.count }) { return best }
        if let open, !open.isEmpty { return open }
        // The Simulator's title is the device ("iPhone 16 Pro"), which isn't the job.
        if app.lowercased() == "simulator" || app.lowercased() == "android emulator" { return "" }
        return tidy(title: title, app: app)
    }

    /// "Steve McKinnon – Portfolio — Aside" → "Steve McKinnon – Portfolio": the browser's own name off the end.
    static func tidy(title: String, app: String) -> String {
        var text = title
        for dash in [" — ", " – ", " - ", " | "] {
            let suffix = dash + app
            if text.lowercased().hasSuffix(suffix.lowercased()) { text = String(text.dropLast(suffix.count)) }
        }
        text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return text.count > 40 ? String(text.prefix(40)).trimmingCharacters(in: .whitespaces) : text
    }

    /// The app a watched screen's picture came from, read from the name Snag gave it ("Bin Man – 3.png",
    /// inside Snag's captures folder). Nil for anything else.
    public static func app(fromCapture path: String, capturesFolder: URL = AppFolders.captures) -> String? {
        let file = URL(fileURLWithPath: path).standardizedFileURL
        guard file.path.hasPrefix(capturesFolder.standardizedFileURL.path + "/"), file.pathExtension.lowercased() == "png" else { return nil }
        var base = file.deletingPathExtension().lastPathComponent
        if let marker = base.range(of: Recheck.captureMarker, options: .backwards) { base = String(base[..<marker.lowerBound]) }
        guard let dash = base.range(of: " – ", options: .backwards), Int(base[dash.upperBound...]) != nil else { return nil }
        let name = String(base[..<dash.lowerBound])
        return name.isEmpty ? nil : name
    }
}

public extension JobBook {
    static let earlierName = "Earlier screens"

    /// The one walk-round from before jobs existed, sorted into jobs by where each screen came from:
    /// watched screens by their app, everything else together. Nothing is left out.
    init(sorting round: WalkRound, capturesFolder: URL = AppFolders.captures) {
        var order: [String] = []
        var groups: [String: [Room]] = [:]
        for room in round.rooms {
            let key = JobSource.app(fromCapture: room.imagePath, capturesFolder: capturesFolder) ?? ""
            if groups[key] == nil { order.append(key) }
            groups[key, default: []].append(room)
        }
        let jobs = order.map { key -> Job in
            // A sign-off was for the whole list; it carries over only if this is all of it.
            let part = WalkRound(startedAt: round.startedAt, rooms: groups[key] ?? [], signedOffAt: order.count == 1 ? round.signedOffAt : nil)
            if key.isEmpty { return Job(name: JobBook.earlierName, round: part) }
            // A browser's or the Simulator's screens: named after it for now, but new ones aren't sent here unasked.
            return Job(name: key, source: JobSource.needsAsking(app: key) ? nil : JobSource.app(key), round: part)
        }
        self.init(jobs: jobs)
    }
}

/// Every job, kept between launches.
public struct JobStore: Sendable {
    public let file: URL
    /// The single walk-round an earlier Snag kept. Sorted into jobs the first time, then set aside.
    public let legacy: WalkRoundStore
    public let capturesFolder: URL

    public init(file: URL = AppFolders.support.appendingPathComponent("jobs.json"),
                legacy: WalkRoundStore = WalkRoundStore(), capturesFolder: URL = AppFolders.captures) {
        self.file = file; self.legacy = legacy; self.capturesFolder = capturesFolder
    }

    public func save(_ book: JobBook) {
        guard let data = try? JSONEncoder().encode(book) else { return }
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: file, options: .atomic)
    }

    public struct Restored: Equatable, Sendable {
        public var book = JobBook()
        /// Screenshots that had gone, so their screens were left out.
        public var missing: [String] = []
        /// A saved file couldn't be read. It's been moved here, out of the way, rather than overwritten.
        public var keptAside: URL?
        /// The jobs were sorted out of an earlier Snag's single walk-round just now.
        public var sortedFromOneList = false
    }

    /// The saved jobs, minus screenshots that have since gone; a screen that was mid-inspection when
    /// the app closed comes back as not inspected. The first time, an earlier Snag's walk-round is
    /// sorted into jobs and its file kept beside the new one.
    public func restore(fileExists: (String) -> Bool = { FileManager.default.fileExists(atPath: $0) }) -> Restored {
        guard let data = try? Data(contentsOf: file) else { return restoreLegacy(fileExists: fileExists) }
        guard var book = try? JSONDecoder().decode(JobBook.self, from: data) else {
            return Restored(keptAside: WalkRoundStore.moveAside(file))
        }
        var missing: [String] = []
        for job in book.jobs {
            let tidied = WalkRoundStore.tidy(job.round, fileExists: fileExists)
            missing += tidied.missing
            var kept = job
            kept.round = tidied.round
            book.replace(kept)
        }
        return Restored(book: book, missing: missing)
    }

    private func restoreLegacy(fileExists: (String) -> Bool) -> Restored {
        let old = legacy.restore(fileExists: fileExists)
        guard let round = old.round else { return Restored(missing: old.missing, keptAside: old.keptAside) }
        let book = JobBook(sorting: round, capturesFolder: capturesFolder)
        save(book)
        // Kept, under a name that says what it is, so the sorting can be checked against it.
        let aside = legacy.file.deletingLastPathComponent().appendingPathComponent("walk-round before jobs.json")
        try? FileManager.default.removeItem(at: aside)
        try? FileManager.default.moveItem(at: legacy.file, to: aside)
        return Restored(book: book, missing: old.missing, sortedFromOneList: book.jobs.count > 1)
    }
}

extension JobBook {
    /// Put back a job that's been changed, by id.
    mutating func replace(_ job: Job) {
        guard let index = jobs.firstIndex(where: { $0.id == job.id }) else { return }
        jobs[index] = job
    }
}


/// A job's screens as the sidebar lists them: web captures grouped by the size they were taken at,
/// everything else left as it is. Nothing is grouped unless there is more than one size to tell apart.
public struct ScreenGroups {
    public struct Sized {
        public var size: WebSize
        public var rooms: [Room]

        /// "3 snags", "clean", or how far he has got.
        public var summary: String {
            let inspected = rooms.filter { $0.state == .done }.count
            guard inspected == rooms.count else { return "\(inspected)/\(rooms.count)" }
            let open = rooms.reduce(0) { $0 + $1.openSnags.count }
            return open == 0 ? "clean" : "\(open) \(open == 1 ? "snag" : "snags")"
        }
    }

    public var loose: [Room]
    public var sized: [Sized]

    public init(_ rooms: [Room]) {
        var bySize: [WebSize: [Room]] = [:]
        var loose: [Room] = []
        for room in rooms {
            if let size = WebShot.size(fromLabel: room.label) { bySize[size, default: []].append(room) } else { loose.append(room) }
        }
        if bySize.count < 2 {
            self.loose = rooms
            self.sized = []
        } else {
            self.loose = loose
            self.sized = WebSize.allCases.compactMap { size in bySize[size].map { Sized(size: size, rooms: $0) } }
        }
    }
}
