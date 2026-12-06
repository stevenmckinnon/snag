import Foundation

// Work an agent asks Snag to do: inspect a page, or look again after a fix. `Snag --mcp` can't do it
// itself (it only reads the saved jobs), so it leaves a request in a folder; the running app takes it
// in, does the capturing and inspecting as it would for the owner, and writes back how it went.

public struct AgentRequest: Codable, Equatable, Identifiable, Sendable {
    public enum Kind: String, Codable, Sendable { case inspect, lookAgain }

    public var id: UUID
    public var kind: Kind
    /// The page to inspect.
    public var url: String?
    /// The job's name, when the agent gave one.
    public var job: String?
    public var sizes: [String]?
    /// Where the job's site runs on this Mac, for a look again.
    public var address: String?
    public var at: Date

    public init(id: UUID = UUID(), kind: Kind, url: String? = nil, job: String? = nil, sizes: [String]? = nil,
                address: String? = nil, at: Date = Date()) {
        self.id = id; self.kind = kind; self.url = url; self.job = job; self.sizes = sizes; self.address = address; self.at = at
    }
}

/// How a request is going, written by the app for the server to read.
public struct AgentStatus: Codable, Equatable, Sendable {
    public enum State: String, Codable, Sendable { case working, done, failed }
    public var state: State
    public var text: String

    public init(_ state: State, _ text: String) { self.state = state; self.text = text }
}

/// The folder requests and their statuses pass through.
public struct RequestBox: Sendable {
    public let folder: URL

    public init(folder: URL = AppFolders.support.appendingPathComponent("requests", isDirectory: true)) {
        self.folder = folder
    }

    private func requestFile(_ id: UUID) -> URL { folder.appendingPathComponent("\(id.uuidString).request.json") }
    private func statusFile(_ id: UUID) -> URL { folder.appendingPathComponent("\(id.uuidString).status.json") }

    public func add(_ request: AgentRequest) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try JSONEncoder().encode(request).write(to: requestFile(request.id), options: .atomic)
    }

    /// The server gave up waiting for the app to start on it.
    public func withdraw(_ id: UUID) { try? FileManager.default.removeItem(at: requestFile(id)) }

    /// Take every waiting request out of the folder, oldest first. A request older than `staleAfter`
    /// was left by an agent that has stopped waiting for it: it is thrown away, not run.
    public func drain(now: Date = Date(), staleAfter: TimeInterval = 120) -> [AgentRequest] {
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        var found: [AgentRequest] = []
        for file in files where file.lastPathComponent.hasSuffix(".request.json") {
            defer { try? FileManager.default.removeItem(at: file) }
            guard let data = try? Data(contentsOf: file), let request = try? JSONDecoder().decode(AgentRequest.self, from: data),
                  now.timeIntervalSince(request.at) <= staleAfter else { continue }
            found.append(request)
        }
        return found.sorted { $0.at < $1.at }
    }

    public func report(_ status: AgentStatus, for id: UUID) {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try? JSONEncoder().encode(status).write(to: statusFile(id), options: .atomic)
    }

    public func status(for id: UUID) -> AgentStatus? {
        guard let data = try? Data(contentsOf: statusFile(id)) else { return nil }
        return try? JSONDecoder().decode(AgentStatus.self, from: data)
    }

    /// The server has passed the answer on.
    public func clear(_ id: UUID) { try? FileManager.default.removeItem(at: statusFile(id)) }

    /// Clear away statuses nobody came back for.
    public func sweep(now: Date = Date(), olderThan age: TimeInterval = 86_400) {
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        for file in files where file.lastPathComponent.hasSuffix(".status.json") {
            let changed = (try? file.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? now
            if now.timeIntervalSince(changed) > age { try? FileManager.default.removeItem(at: file) }
        }
    }
}

/// The decisions about an agent's request that need no window: which job, which sizes, what to say back.
public enum AgentWork {
    /// The most screens an agent may have him inspect on one job before the owner is asked.
    public static let defaultLimit = 40
    public static let limitRange = 1...500

    public struct Refusal: Error, Equatable, Sendable {
        public var message: String
        public init(_ message: String) { self.message = message }
    }

    public enum Target: Equatable, Sendable {
        case job(Job.ID)
        /// No such job yet: make one with this name, fed by this source if it is a site.
        case new(name: String, source: String?)
    }

    static func names(_ jobs: [Job]) -> String {
        jobs.isEmpty ? "none yet" : jobs.map { JobSheet.oneLine($0.displayName) }.joined(separator: ", ")
    }

    static func match(_ name: String, in jobs: [Job]) -> Job? {
        let wanted = name.lowercased()
        if let exact = jobs.first(where: { $0.displayName.lowercased() == wanted }) { return exact }
        let close = jobs.filter { $0.displayName.lowercased().contains(wanted) || wanted.contains($0.displayName.lowercased()) }
        return close.count == 1 ? close[0] : nil
    }

    static func hostAndPort(_ url: URL) -> String {
        let host = (url.host ?? "").lowercased()
        return url.port.map { "\(host):\($0)" } ?? host
    }

    /// True for a page on the owner's own machine or network, where a site is being worked on.
    public static func isLocal(_ url: URL) -> Bool { WebShot.isLocal(host: url.host ?? "") }

    /// Which job a page's screens go on. A live site files itself by its host. A local address says
    /// nothing about whose site it is, so the job has to be named, or already be known to run there.
    public static func target(url: URL, named: String?, in book: JobBook) -> Result<Target, Refusal> {
        let jobs = book.jobs.filter { !$0.isBlank }
        let local = isLocal(url)
        let source = local ? nil : JobSource.site(WebShot.site(url))
        if let name = named?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty {
            if let found = match(name, in: jobs) { return .success(.job(found.id)) }
            return .success(.new(name: name, source: source))
        }
        if let source {
            if let found = jobs.first(where: { $0.source == source }) { return .success(.job(found.id)) }
            return .success(.new(name: WebShot.site(url), source: source))
        }
        let here = jobs.filter { job in
            job.localAddress.flatMap(WebShot.address(from:)).map { hostAndPort($0) == hostAndPort(url) } ?? false
        }
        if here.count == 1 { return .success(.job(here[0].id)) }
        return .failure(Refusal("\(hostAndPort(url)) is a local address, so say which job these screens are for: pass job, with an existing job's name or a name for a new one (the site or project's name). Jobs: \(names(jobs))."))
    }

    /// The job to look again at: the one named, or the only one with reported fixes.
    public static func jobToLookAgain(named: String?, in book: JobBook) -> Result<Job, Refusal> {
        let jobs = book.jobs.filter { !$0.isBlank }
        if let name = named?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty {
            if let found = match(name, in: jobs) { return .success(found) }
            return .failure(Refusal("No job called \"\(name)\". Jobs: \(names(jobs))."))
        }
        let claimed = jobs.filter { $0.round.rooms.contains { $0.snags.contains(where: \.isClaimed) } }
        if claimed.count == 1 { return .success(claimed[0]) }
        return .failure(Refusal(claimed.isEmpty
            ? "No job has snags reported fixed. Use mark_fixed on what you fixed first."
            : "Say which job. Jobs with fixes to check: \(names(claimed))."))
    }

    /// Phone and desktop unless told: each size is up to eight paid screens a page.
    public static func sizes(_ names: [String]?) -> [WebSize] {
        let asked = (names ?? []).compactMap { WebSize(rawValue: $0.lowercased().trimmingCharacters(in: .whitespaces)) }
        let wanted = asked.isEmpty ? [.phone, .desktop] : asked
        return WebSize.allCases.filter(wanted.contains)
    }

    /// Whether a screen was captured from this page, wherever it was served from: the path and query
    /// match, so the live site and the owner's own machine count as the same page.
    public static func samePage(_ origin: WebOrigin, as url: URL) -> Bool {
        guard let captured = URL(string: origin.url) else { return false }
        func path(_ url: URL) -> String {
            let trimmed = url.path.hasSuffix("/") ? String(url.path.dropLast()) : url.path
            return trimmed.isEmpty ? "/" : trimmed
        }
        return path(captured) == path(url) && (captured.query ?? "") == (url.query ?? "")
    }

    public static func overLimit(_ limit: Int, job: String) -> String {
        "He has inspected \(limit) \(limit == 1 ? "screen" : "screens") on \"\(JobSheet.oneLine(job))\" at an agent's request, which is the owner's limit. Each one is a paid call on their account. Stop here and tell the owner: they can allow more in Snag, on that job's snag list."
    }

    /// What an inspection found, for the agent that asked.
    public static func inspected(_ rooms: [Room], job: String, notes: [String]) -> String {
        let failed = rooms.filter { if case .failed = $0.state { return true } else { return false } }
        let open = rooms.reduce(0) { $0 + $1.openSnags.count }
        var lines = ["# Inspected: \(JobSheet.oneLine(job))", "",
                     "\(rooms.count) \(rooms.count == 1 ? "screen" : "screens") inspected, \(open) \(open == 1 ? "snag" : "snags") found. Regions are percentages of the screenshot, from its top-left."]
        for room in rooms where !room.openSnags.isEmpty { lines += AgentServer.lines(for: room, snags: room.openSnags) }
        if open == 0, failed.isEmpty { lines += ["", "Nothing to fix on these screens."] }
        if !failed.isEmpty { lines += ["", "\(failed.count) \(failed.count == 1 ? "screen" : "screens") couldn't be inspected; the owner can retry them in Snag."] }
        if !notes.isEmpty { lines += [""] + notes.map { "Note: \(JobSheet.oneLine($0))" } }
        if open > 0 {
            lines += ["", "Fix what is plainly a fault, mark_fixed each one, then call look_again to have him check your fixes. Use query_snag for anything the code shows is deliberate."]
        }
        return lines.joined(separator: "\n")
    }

    /// What a look again found, for the agent that asked.
    public static func lookedAgain(job: String, gone: [Snag], still: [(room: Room, snags: [Snag])], unchecked: Int, notes: [String]) -> String {
        let left = still.reduce(0) { $0 + $1.snags.count }
        var lines = ["# Looked again: \(JobSheet.oneLine(job))", "",
                     "\(gone.count) \(gone.count == 1 ? "snag is" : "snags are") gone and ticked off. \(left) \(left == 1 ? "is" : "are") still there."]
        if !gone.isEmpty { lines += ["", "## Gone"] + gone.map { "- [\(AgentServer.short($0.id))] \(JobSheet.oneLine($0.title))" } }
        if left > 0 {
            lines += ["", "## Still there", "", "He looked at the page as it is now and these are still visible. Any you reported fixed are back on your list."]
            for item in still where !item.snags.isEmpty { lines += AgentServer.lines(for: item.room, snags: item.snags) }
        }
        if unchecked > 0 { lines += ["", "\(unchecked) reported \(unchecked == 1 ? "fix" : "fixes") couldn't be checked and \(unchecked == 1 ? "waits" : "wait") for the owner."] }
        if !notes.isEmpty { lines += [""] + notes.map { "Note: \(JobSheet.oneLine($0))" } }
        if left > 0 { lines += ["", "Fix those, mark_fixed, and look_again once more. If one can't or shouldn't be fixed, query_snag it and stop."] }
        return lines.joined(separator: "\n")
    }
}
