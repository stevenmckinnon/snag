import Foundation
import ImageIO

// Snag as an MCP server: a coding agent, wherever the owner works, asks for a job's snags, looks at
// the screenshots and says what it fixed. Run as `Snag --mcp`, speaking JSON-RPC over stdin and stdout.
// It reads the saved jobs and never changes them: what the agent says goes in an inbox the app takes in.

/// What an agent says about some snags, waiting for the app to take it in: that it fixed them, or
/// that it doubts they are snags.
public struct Claim: Codable, Equatable, Sendable {
    public enum Kind: String, Codable, Sendable { case fixed, query }

    public var snags: [UUID]
    public var note: String
    public var at: Date
    public var kind: Kind

    public init(snags: [UUID], note: String, at: Date = Date(), kind: Kind = .fixed) {
        self.snags = snags; self.note = note; self.at = at; self.kind = kind
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        snags = try c.decode([UUID].self, forKey: .snags)
        note = (try? c.decode(String.self, forKey: .note)) ?? ""
        at = (try? c.decode(Date.self, forKey: .at)) ?? Date()
        kind = (try? c.decode(Kind.self, forKey: .kind)) ?? .fixed
    }
}

/// A folder of claims. The server writes one file each; the app reads them in and deletes them.
public struct ClaimInbox: Sendable {
    public let folder: URL

    public init(folder: URL = AppFolders.support.appendingPathComponent("inbox", isDirectory: true)) {
        self.folder = folder
    }

    public func add(_ claim: Claim) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let data = try JSONEncoder().encode(claim)
        try data.write(to: folder.appendingPathComponent("\(UUID().uuidString).json"), options: .atomic)
    }

    /// Every claim waiting, oldest first, with the file it is in. A file that can't be read is left out.
    public func pending() -> [(file: URL, claim: Claim)] {
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        return files.filter { $0.pathExtension == "json" }
            .compactMap { file in
                guard let data = try? Data(contentsOf: file), let claim = try? JSONDecoder().decode(Claim.self, from: data) else { return nil }
                return (file, claim)
            }
            .sorted { $0.claim.at < $1.claim.at }
    }

    /// Take every waiting claim out of the inbox and hand it back.
    public func drain() -> [Claim] {
        let waiting = pending()
        for item in waiting { try? FileManager.default.removeItem(at: item.file) }
        return waiting.map(\.claim)
    }
}

public extension JobBook {
    /// Note on each of these open snags what an agent says about it. Returns how many were noted.
    @discardableResult
    mutating func take(_ claim: Claim) -> Int {
        let ids = Set(claim.snags)
        var noted = 0
        for room in jobs.flatMap(\.round.rooms) where room.snags.contains(where: { ids.contains($0.id) }) {
            updateRoom(room.id) { room in
                for s in room.snags.indices where ids.contains(room.snags[s].id) && room.snags[s].status == .open {
                    // The latest word stands: a snag is reported fixed or queried, not both.
                    switch claim.kind {
                    case .fixed: room.snags[s].claim = claim.note; room.snags[s].query = nil
                    case .query: room.snags[s].query = claim.note; room.snags[s].claim = nil
                    }
                    noted += 1
                }
            }
        }
        return noted
    }
}

public struct AgentServer {
    public static let protocolVersions = ["2025-06-18", "2025-03-26", "2024-11-05"]
    /// The longest edge of a screenshot sent to an agent, in pixels.
    public static let screenshotEdge = 1568

    public var version: String
    /// The jobs as they are now, read afresh for every call.
    public var book: () -> JobBook
    public var inbox: ClaimInbox
    /// A screenshot made small enough to send: JPEG data, or nil if the file can't be read.
    public var screenshot: (String) -> Data?
    /// Where work for the running app is left, and how it answers.
    public var requests = RequestBox()
    /// Open the Snag app, when a request has sat untaken: it may not be running.
    public var wake: () -> Void = {}
    public var sleep: (TimeInterval) -> Void = { Thread.sleep(forTimeInterval: $0) }
    /// How long one call waits for the app before telling the agent to wait again. Under a minute,
    /// because some agents give a tool call no longer.
    public var waitLimit: TimeInterval = 50
    /// How long a request may sit before the app is taken to be closed.
    public var startLimit: TimeInterval = 25

    public init(version: String, store: JobStore = JobStore(), inbox: ClaimInbox = ClaimInbox()) {
        self.version = version
        self.inbox = inbox
        self.book = { AgentServer.read(store) }
        self.screenshot = { AgentServer.jpeg(of: $0) }
    }

    public init(version: String, inbox: ClaimInbox, book: @escaping () -> JobBook, screenshot: @escaping (String) -> Data?) {
        self.version = version; self.inbox = inbox; self.book = book; self.screenshot = screenshot
    }

    /// The saved jobs, read without touching the file. Empty if there is none yet or it can't be read.
    static func read(_ store: JobStore) -> JobBook {
        guard let data = try? Data(contentsOf: store.file), let book = try? JSONDecoder().decode(JobBook.self, from: data) else { return JobBook() }
        return book
    }

    static func jpeg(of path: String) -> Data? {
        guard let source = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: screenshotEdge,
            kCGImageSourceCreateThumbnailWithTransform: true,
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, "public.jpeg" as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: 0.82] as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return data as Data
    }

    static let instructions = """
    Snag is a Mac app that inspects an app's or site's screens and lists the visual faults it finds ("snags"). \
    Each app or site is a job. Use list_jobs to see them, get_snags for one job's open snags, and get_screenshot \
    to see a screen before changing anything. Fix what is plainly a fault, then call mark_fixed with the ids of \
    the snags you changed code for and a short note of what you changed. Only mark what you fixed, one call per snag with a note about that snag alone. The inspector \
    sees pixels, not code: if the code shows something is deliberate, or it is test data or a capture quirk, or \
    it can't be fixed safely, don't change it and don't skip it silently; call query_snag with your reason. You \
    can't dismiss a snag yourself. The owner rules on every fix and every query in Snag. \
    For a website you can run the whole round yourself: inspect_page has him capture and inspect a page (give the \
    address the site runs at on this Mac while you work on it), and after mark_fixed, look_again has him load the \
    pages afresh and check your fixes. Repeat until look_again reports nothing still there, or what is left is \
    queried. For an app in a simulator, you drive and he looks: put a screen up on the running simulator, then \
    inspect_simulator has him capture and inspect what it is showing (say which job). After mark_fixed, rebuild, \
    put the same screen back up and call look_again with that screen's id. Every screen he inspects is a paid call on the owner's account, so don't inspect pages or screens you weren't \
    asked about or re-inspect without a change, and stop when Snag says the owner's limit is reached.
    """

    // MARK: JSON-RPC

    /// One line in, one line out. Nil when the line was a notification, which gets no answer.
    public func handle(line: String) -> String? {
        guard let data = line.data(using: .utf8), let message = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return Self.encode(["jsonrpc": "2.0", "id": NSNull(), "error": ["code": -32700, "message": "Parse error"]])
        }
        guard let id = message["id"], !(id is NSNull) else { return nil }
        guard let method = message["method"] as? String else {
            return Self.encode(["jsonrpc": "2.0", "id": id, "error": ["code": -32600, "message": "Invalid request"]])
        }
        let params = message["params"] as? [String: Any] ?? [:]
        switch method {
        case "initialize":
            let asked = params["protocolVersion"] as? String
            let agreed = asked.flatMap { Self.protocolVersions.contains($0) ? $0 : nil } ?? Self.protocolVersions[0]
            return Self.result(id, [
                "protocolVersion": agreed,
                "capabilities": ["tools": [String: Any]()],
                "serverInfo": ["name": "snag", "title": "Snag", "version": version],
                "instructions": Self.instructions,
            ])
        case "ping":
            return Self.result(id, [String: Any]())
        case "tools/list":
            return Self.result(id, ["tools": Self.tools])
        case "tools/call":
            guard let name = params["name"] as? String else {
                return Self.encode(["jsonrpc": "2.0", "id": id, "error": ["code": -32602, "message": "Missing tool name"]])
            }
            let arguments = params["arguments"] as? [String: Any] ?? [:]
            guard let reply = call(name, arguments) else {
                return Self.encode(["jsonrpc": "2.0", "id": id, "error": ["code": -32602, "message": "Unknown tool: \(name)"]])
            }
            return Self.result(id, reply.json)
        default:
            return Self.encode(["jsonrpc": "2.0", "id": id, "error": ["code": -32601, "message": "Method not found: \(method)"]])
        }
    }

    static func result(_ id: Any, _ result: [String: Any]) -> String {
        encode(["jsonrpc": "2.0", "id": id, "result": result])
    }

    static func encode(_ object: [String: Any]) -> String {
        let data = (try? JSONSerialization.data(withJSONObject: object, options: [.withoutEscapingSlashes])) ?? Data("{}".utf8)
        return String(decoding: data, as: UTF8.self)
    }

    // MARK: Tools

    struct Reply: Error {
        var text: String
        var image: Data?
        var isError = false

        var json: [String: Any] {
            var content: [[String: Any]] = [["type": "text", "text": text]]
            if let image { content.append(["type": "image", "data": image.base64EncodedString(), "mimeType": "image/jpeg"]) }
            return ["content": content, "isError": isError]
        }

        static func problem(_ text: String) -> Reply { Reply(text: text, isError: true) }
    }

    static let tools: [[String: Any]] = [
        [
            "name": "list_jobs",
            "title": "List Snag jobs",
            "description": "Every job in Snag (one per app or site): its name, how many snags are open, and the project folder its code is in if the owner has chosen one. Start here to find the job that matches the project you are working in.",
            "inputSchema": ["type": "object", "properties": [String: Any]()],
            "annotations": ["readOnlyHint": true],
        ],
        [
            "name": "get_snags",
            "title": "Get a job's open snags",
            "description": "The open snags on one job, screen by screen: what is wrong, how bad, where on the screenshot, and each snag's id. Snags you have already reported fixed are listed apart. Look at a screen with get_screenshot before changing code for it.",
            "inputSchema": [
                "type": "object",
                "properties": ["job": ["type": "string", "description": "The job's name, as list_jobs gives it. May be left out when only one job has open snags."]],
            ],
            "annotations": ["readOnlyHint": true],
        ],
        [
            "name": "get_screenshot",
            "title": "See a screen",
            "description": "The screenshot of one screen, as an image, so you can see the faults for yourself. Regions in get_snags are percentages of this image from its top-left.",
            "inputSchema": [
                "type": "object",
                "properties": ["screen": ["type": "string", "description": "The screen's id, from get_snags."]],
                "required": ["screen"],
            ],
            "annotations": ["readOnlyHint": true],
        ],
        [
            "name": "mark_fixed",
            "title": "Report snags fixed",
            "description": "Tell the owner which snags you have changed code to fix. Snag shows them as reported fixed; they stay open until the owner checks. Only report snags you actually fixed. Call this once per snag, so each carries its own note; put several ids in one call only when the very same change fixed them all.",
            "inputSchema": [
                "type": "object",
                "properties": [
                    "snags": ["type": "array", "items": ["type": "string"], "description": "Snag ids, from get_snags."],
                    "note": ["type": "string", "description": "One or two short sentences on what you changed for this snag and where (file), for the owner. It is shown on every snag in this call, so say nothing about other snags."],
                ],
                "required": ["snags"],
            ],
        ],
        [
            "name": "query_snag",
            "title": "Query a snag",
            "description": "Say you doubt a snag is a real fault, or that it shouldn't be fixed as described, and why: the code shows it is deliberate, it is test data or a quirk of the capture, or the fix would break something. This only asks. The snag stays open and the owner decides; you cannot dismiss it.",
            "inputSchema": [
                "type": "object",
                "properties": [
                    "snag": ["type": "string", "description": "The snag's id, from get_snags."],
                    "reason": ["type": "string", "description": "One or two sentences the owner can check, naming the file or evidence."],
                ],
                "required": ["snag", "reason"],
            ],
        ],
        [
            "name": "inspect_page",
            "title": "Have a web page inspected",
            "description": "Ask Snag to capture a web page, top to bottom, and inspect it for visual faults. Returns the snags found, like get_snags. Use the address the site runs at on this Mac while you are working on it (a dev server), so fixes show. Each screen inspected is a paid call on the owner's account: a long page at two sizes can be sixteen. Takes a minute or more; if it is still going when this returns, call wait_for_snag. A page that already has open snags is not inspected again: fix those and use look_again.",
            "inputSchema": [
                "type": "object",
                "properties": [
                    "url": ["type": "string", "description": "The page's address, e.g. http://localhost:3000/pricing."],
                    "job": ["type": "string", "description": "The job these screens belong to: an existing job's name from list_jobs, or a name for a new one (the site or project's name). Needed for a local address no job is known to run at."],
                    "sizes": ["type": "array", "items": ["type": "string", "enum": ["phone", "tablet", "desktop"]], "description": "Screen sizes to capture. Phone and desktop if left out."],
                ],
                "required": ["url"],
            ],
        ],
        [
            "name": "inspect_simulator",
            "title": "Have a simulator's screen inspected",
            "description": "Ask Snag to capture what a running iOS, iPadOS, tvOS, watchOS or visionOS simulator is showing right now and inspect it for visual faults. Returns the snags found, like get_snags. You put the screen up first (launch the app and navigate with your own tools); he only looks. One paid call on the owner's account per screen. A screen he has already inspected on the job is not inspected again. Takes up to a minute; if it is still going when this returns, call wait_for_snag.",
            "inputSchema": [
                "type": "object",
                "properties": [
                    "job": ["type": "string", "description": "The job these screens belong to: an existing job's name from list_jobs, or a name for a new one (the app's name)."],
                    "device": ["type": "string", "description": "Which simulator, by name (\"iPhone 16 Pro\") or id, when more than one is running."],
                ],
                "required": ["job"],
            ],
        ],
        [
            "name": "look_again",
            "title": "Have fixes checked",
            "description": "After mark_fixed, ask Snag to look again at the screens with fixes you reported. What has gone is ticked off; what is still visible comes back on your list. One paid call per screen. For a website, leave screen out: he loads the job's pages afresh himself. For a screen captured from a simulator, rebuild and put that screen back up on the simulator first, then pass its screen id: he captures the simulator and checks that one screen. Screenshots the owner gave wait for the owner. Takes a minute or more; if it is still going when this returns, call wait_for_snag.",
            "inputSchema": [
                "type": "object",
                "properties": [
                    "job": ["type": "string", "description": "The job's name. May be left out when only one job has fixes reported."],
                    "address": ["type": "string", "description": "Where the site runs on this Mac, e.g. localhost:3000. Needed once per job; Snag remembers it."],
                    "screen": ["type": "string", "description": "For a simulator screen: its screen id from get_snags, once the simulator is showing it again."],
                ],
            ],
        ],
        [
            "name": "wait_for_snag",
            "title": "Wait for an inspection",
            "description": "Carry on waiting for an inspect_page, inspect_simulator or look_again that was still going, and get its result.",
            "inputSchema": [
                "type": "object",
                "properties": ["request": ["type": "string", "description": "The request id that the call that was still going gave."]],
                "required": ["request"],
            ],
            "annotations": ["readOnlyHint": true],
        ],
    ]

    /// The jobs with claims still in the inbox already noted, so an agent sees what it has reported
    /// even when Snag isn't open to take it in.
    func current() -> JobBook {
        var now = book()
        for item in inbox.pending() { now.take(item.claim) }
        return now
    }

    func call(_ name: String, _ arguments: [String: Any]) -> Reply? {
        switch name {
        case "list_jobs": return listJobs()
        case "get_snags": return getSnags(job: arguments["job"] as? String)
        case "get_screenshot": return getScreenshot(arguments["screen"] as? String)
        case "mark_fixed":
            let ids = (arguments["snags"] as? [Any] ?? []).compactMap { $0 as? String }
            return markFixed(ids, note: arguments["note"] as? String)
        case "query_snag":
            return querySnag(arguments["snag"] as? String, reason: arguments["reason"] as? String)
        case "inspect_page":
            guard let url = (arguments["url"] as? String)?.trimmingCharacters(in: .whitespaces), !url.isEmpty else {
                return .problem("Give the page's address.")
            }
            if let problem = WebShot.addressProblem(url) { return .problem(problem) }
            let sizes = (arguments["sizes"] as? [Any])?.compactMap { $0 as? String }
            return ask(AgentRequest(kind: .inspect, url: url, job: arguments["job"] as? String, sizes: sizes))
        case "look_again":
            let address = (arguments["address"] as? String)?.trimmingCharacters(in: .whitespaces)
            if let address, !address.isEmpty, let problem = WebShot.addressProblem(address) { return .problem(problem) }
            let screen = (arguments["screen"] as? String)?.trimmingCharacters(in: .whitespaces)
            return ask(AgentRequest(kind: .lookAgain, job: arguments["job"] as? String, address: (address ?? "").isEmpty ? nil : address,
                                    screen: (screen ?? "").isEmpty ? nil : screen))
        case "inspect_simulator":
            guard let job = (arguments["job"] as? String)?.trimmingCharacters(in: .whitespaces), !job.isEmpty else {
                return .problem("Say which job these screens are for: an existing job's name from list_jobs, or a name for a new one (the app's name).")
            }
            let device = (arguments["device"] as? String)?.trimmingCharacters(in: .whitespaces)
            return ask(AgentRequest(kind: .simulator, job: job, device: (device ?? "").isEmpty ? nil : device))
        case "wait_for_snag":
            let text = (arguments["request"] as? String ?? "").trimmingCharacters(in: CharacterSet(charactersIn: " []\""))
            guard let id = UUID(uuidString: text) else { return .problem("Give the request id that the call that was still going gave.") }
            return wait(for: id, fresh: false)
        default: return nil
        }
    }

    // MARK: Work for the running app

    func ask(_ request: AgentRequest) -> Reply {
        do {
            try requests.add(request)
        } catch {
            return .problem("Couldn't ask Snag: \(error.localizedDescription)")
        }
        return wait(for: request.id, fresh: true)
    }

    /// Wait for the app's answer. A fresh request the app hasn't started on means Snag may be closed:
    /// it is opened once, and the request is withdrawn if nothing takes it.
    func wait(for id: UUID, fresh: Bool) -> Reply {
        var waited: TimeInterval = 0
        var woken = false
        var last = "Waiting for Snag."
        while waited < waitLimit {
            if let status = requests.status(for: id) {
                switch status.state {
                case .done:
                    requests.clear(id)
                    return Reply(text: status.text)
                case .failed:
                    requests.clear(id)
                    return .problem(status.text)
                case .working:
                    last = status.text
                }
            } else if !fresh {
                return .problem("No inspection with that id is going. It may have finished and been collected already: get_snags has the job's snags.")
            } else {
                if waited >= 3, !woken {
                    wake()
                    woken = true
                }
                if waited >= startLimit {
                    requests.withdraw(id)
                    return .problem("Snag didn't answer: the app isn't open and couldn't be opened. Ask the owner to open Snag, then try again.")
                }
            }
            sleep(0.5)
            waited += 0.5
        }
        return Reply(text: "Still going: \(last) This can take a few minutes. Call wait_for_snag with request \"\(id.uuidString)\" to carry on waiting.")
    }

    /// The longest note kept on a snag.
    public static let noteLimit = 600

    /// A note cut to length at the end of a word, with an ellipsis so it doesn't read as finished.
    static func trimmed(_ words: String) -> String {
        guard words.count > noteLimit else { return words }
        let cut = words.prefix(noteLimit)
        let whole = cut.lastIndex(of: " ").map { cut[..<$0] } ?? cut
        return whole.trimmingCharacters(in: CharacterSet(charactersIn: " ,;:(")) + "…"
    }

    /// The first eight characters of an id: short enough to read and repeat, long enough to be one screen or snag.
    public static func short(_ id: UUID) -> String { String(id.uuidString.prefix(8)).lowercased() }

    static func counts(_ job: Job) -> (open: Int, claimed: Int, queried: Int, screens: Int) {
        let snags = job.round.rooms.flatMap(\.openSnags)
        return (snags.filter(\.isUntouched).count, snags.filter(\.isClaimed).count, snags.filter(\.isQueried).count, job.round.rooms.count)
    }

    func listJobs() -> Reply {
        let jobs = current().jobs.filter { !$0.isBlank }
        guard !jobs.isEmpty else { return Reply(text: "Snag has no jobs yet. The owner adds screens in the Snag app first.") }
        var lines = ["Jobs in Snag:"]
        for job in jobs {
            let count = Self.counts(job)
            var line = "- \(JobSheet.oneLine(job.displayName)): \(count.open) open \(count.open == 1 ? "snag" : "snags") on \(count.screens) \(count.screens == 1 ? "screen" : "screens")"
            if count.claimed > 0 { line += ", \(count.claimed) reported fixed and waiting for the owner" }
            if count.queried > 0 { line += ", \(count.queried) queried and waiting for the owner" }
            line += ". Project folder: \(job.projectFolder ?? "not chosen")."
            lines.append(line)
        }
        return Reply(text: lines.joined(separator: "\n"))
    }

    func find(_ name: String?, in book: JobBook) -> Result<Job, Reply> {
        let jobs = book.jobs.filter { !$0.isBlank }
        let names = jobs.map { JobSheet.oneLine($0.displayName) }.joined(separator: ", ")
        guard let name = name?.trimmingCharacters(in: .whitespaces), !name.isEmpty else {
            let withOpen = jobs.filter { Self.counts($0).open > 0 }
            if withOpen.count == 1 { return .success(withOpen[0]) }
            if jobs.isEmpty { return .failure(.problem("Snag has no jobs yet.")) }
            return .failure(.problem(withOpen.isEmpty ? "No job has open snags. Jobs: \(names)." : "Say which job. Jobs: \(names)."))
        }
        let wanted = name.lowercased()
        if let exact = jobs.first(where: { $0.displayName.lowercased() == wanted }) { return .success(exact) }
        let close = jobs.filter { $0.displayName.lowercased().contains(wanted) || wanted.contains($0.displayName.lowercased()) }
        if close.count == 1 { return .success(close[0]) }
        return .failure(.problem("No job called \"\(name)\". Jobs: \(names)."))
    }

    func getSnags(job name: String?) -> Reply {
        let job: Job
        switch find(name, in: current()) {
        case .success(let found): job = found
        case .failure(let reply): return reply
        }
        let rooms = job.round.rooms.filter { !$0.openSnags.isEmpty }
        var lines = ["# Snag list: \(JobSheet.oneLine(job.displayName))", ""]
        lines.append("Project folder: \(job.projectFolder ?? "not chosen in Snag").")
        let house = HouseRules.lines(job.houseRules)
        if !house.isEmpty {
            lines.append("")
            lines.append("The owner's house rules for this job (what is deliberate, and how it is meant to look). The inspector goes by these; don't change the code against them:")
            lines += house.map { "- \($0)" }
            lines.append("")
        }
        guard rooms.contains(where: { $0.openSnags.contains(where: \.isUntouched) }) else {
            let count = Self.counts(job)
            lines.append(count.claimed + count.queried == 0 ? "No open snags."
                         : "Nothing left to do: \(count.claimed) reported fixed and \(count.queried) queried, waiting for the owner in Snag.")
            return Reply(text: lines.joined(separator: "\n"))
        }
        lines.append("Visual faults found on these screens. Regions are percentages of the screenshot, from its top-left.")
        var waiting: [String] = []
        var queried: [String] = []
        for room in rooms {
            let todo = room.openSnags.filter(\.isUntouched)
            for snag in room.openSnags where snag.isClaimed {
                waiting.append("- [\(Self.short(snag.id))] \(JobSheet.oneLine(snag.title))")
            }
            for snag in room.openSnags where snag.isQueried {
                queried.append("- [\(Self.short(snag.id))] \(JobSheet.oneLine(snag.title)). Queried because: \(JobSheet.oneLine(snag.query ?? ""))")
            }
            guard !todo.isEmpty else { continue }
            lines += Self.lines(for: room, snags: todo)
        }
        if !waiting.isEmpty {
            lines += ["", "## Already reported fixed", "", "Waiting for the owner to check. Leave these alone unless asked."] + waiting
        }
        if !queried.isEmpty {
            lines += ["", "## Already queried", "", "An agent doubted these and the owner hasn't ruled yet. Don't fix or query them again."] + queried
        }
        return Reply(text: lines.joined(separator: "\n"))
    }

    /// One screen's heading and these snags of its, as an agent is given them.
    static func lines(for room: Room, snags: [Snag]) -> [String] {
        var lines = ["", "## \(JobSheet.oneLine(room.screen ?? room.label))", "",
                     "Screen id: \(short(room.id)). Screenshot file: \(room.imagePath)", ""]
        for snag in snags {
            let box = snag.box
            let region = "x \(JobSheet.percent(box.x)), y \(JobSheet.percent(box.y)), \(JobSheet.percent(box.w)) wide, \(JobSheet.percent(box.h)) tall"
            lines.append("- [\(short(snag.id))] **\(JobSheet.oneLine(snag.title))** (\(snag.severity.rawValue)). \(JobSheet.oneLine(snag.detail)) Region: \(region).")
        }
        return lines
    }

    func getScreenshot(_ screen: String?) -> Reply {
        guard let wanted = screen?.trimmingCharacters(in: .whitespaces).lowercased(), !wanted.isEmpty else {
            return .problem("Give the screen's id, from get_snags.")
        }
        let rooms = current().jobs.flatMap(\.round.rooms).filter { $0.id.uuidString.lowercased().hasPrefix(wanted) }
        guard let room = rooms.first, rooms.count == 1 else {
            return .problem(rooms.isEmpty ? "No screen with the id \(wanted). Ids come from get_snags." : "More than one screen starts with \(wanted). Use the whole id.")
        }
        guard let image = screenshot(room.imagePath) else {
            return .problem("The screenshot can't be read any more: \(room.imagePath)")
        }
        return Reply(text: "\(JobSheet.oneLine(room.screen ?? room.label)). The full-size file is at \(room.imagePath)", image: image)
    }

    func markFixed(_ ids: [String], note: String?) -> Reply {
        let wanted = ids.map { $0.trimmingCharacters(in: CharacterSet(charactersIn: " []")).lowercased() }.filter { !$0.isEmpty }
        guard !wanted.isEmpty else { return .problem("Give the ids of the snags you fixed, from get_snags.") }
        let open = current().jobs.flatMap(\.round.rooms).flatMap(\.openSnags)
        var found: [Snag] = []
        var unknown: [String] = []
        for id in wanted {
            let matches = open.filter { $0.id.uuidString.lowercased().hasPrefix(id) }
            if matches.count == 1 { found.append(matches[0]) } else { unknown.append(id) }
        }
        guard !found.isEmpty else {
            return .problem("None of those ids is an open snag: \(unknown.joined(separator: ", ")). Ids come from get_snags.")
        }
        let words = JobSheet.oneLine(note ?? "")
        do {
            try inbox.add(Claim(snags: found.map(\.id), note: Self.trimmed(words)))
        } catch {
            return .problem("Couldn't tell Snag: \(error.localizedDescription)")
        }
        var text = "Reported \(found.count) fixed: \(found.map { JobSheet.oneLine($0.title) }.joined(separator: "; ")). They stay open in Snag until the owner checks them there with Look again."
        if !unknown.isEmpty { text += " Not found, so not reported: \(unknown.joined(separator: ", "))." }
        return Reply(text: text)
    }

    func querySnag(_ id: String?, reason: String?) -> Reply {
        let wanted = (id ?? "").trimmingCharacters(in: CharacterSet(charactersIn: " []")).lowercased()
        guard !wanted.isEmpty else { return .problem("Give the snag's id, from get_snags.") }
        let words = JobSheet.oneLine(reason ?? "")
        guard !words.isEmpty else { return .problem("Give the reason, so the owner can check it.") }
        let matches = current().jobs.flatMap(\.round.rooms).flatMap(\.openSnags).filter { $0.id.uuidString.lowercased().hasPrefix(wanted) }
        guard let snag = matches.first, matches.count == 1 else {
            return .problem("\(wanted) isn't an open snag. Ids come from get_snags.")
        }
        do {
            try inbox.add(Claim(snags: [snag.id], note: Self.trimmed(words), kind: .query))
        } catch {
            return .problem("Couldn't tell Snag: \(error.localizedDescription)")
        }
        return Reply(text: "Queried: \(JobSheet.oneLine(snag.title)). It stays open in Snag, with your reason, until the owner rules. Leave the code for it as it is.")
    }

    /// The prompt the owner pastes where their agent is. For a site, it has the agent check its own
    /// fixes, so the owner isn't the one carrying snags back and forth.
    public static func prompt(job: String, web: Bool = false, simulator: Bool = false) -> String {
        var text = "Fix the open snags on the \"\(JobSheet.oneLine(job))\" job in Snag. Use the snag MCP server: get_snags for the list, get_screenshot to look at each screen before changing anything, then mark_fixed with the ids of the ones you fixed and a note of what you changed. If the code shows one is deliberate or shouldn't be changed, use query_snag with your reason instead of fixing or skipping it."
        if web {
            text += " When you've marked your fixes, call look_again (give the address the site runs at on this Mac the first time) so he checks them, and keep going until nothing you fixed is still there."
        }
        if simulator {
            text += " For a screen he captured from a simulator: rebuild, put that screen back up on the simulator and call look_again with its screen id, so he checks your fixes there too."
        }
        return text
    }

    /// What to run so Claude Code, in every project on this Mac, can reach Snag.
    public static func claudeCodeCommand(executable: String) -> String {
        "claude mcp add --scope user snag -- \"\(executable)\" --mcp"
    }

    /// The same, as the block other apps ask for in their MCP settings.
    public static func config(executable: String) -> String {
        let object: [String: Any] = ["mcpServers": ["snag": ["command": executable, "args": ["--mcp"]]]]
        let data = (try? JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .withoutEscapingSlashes, .sortedKeys])) ?? Data()
        return String(decoding: data, as: UTF8.self)
    }
}
