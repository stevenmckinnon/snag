import CoreGraphics
import CoreText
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

    /// Where files that can't be read as claims are put, so they aren't tried again on every drain.
    public var unreadable: URL { folder.appendingPathComponent("unreadable", isDirectory: true) }

    /// Take every waiting claim out of the inbox and hand it back. A file that can't be read as a
    /// claim is moved to `unreadable`, out of the way.
    public func drain() -> [Claim] {
        let waiting = pending()
        for item in waiting { try? FileManager.default.removeItem(at: item.file) }
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        for file in files where file.pathExtension == "json" {
            // Tried again here: a good claim that arrived since `pending()` is left for the next drain.
            if let data = try? Data(contentsOf: file), (try? JSONDecoder().decode(Claim.self, from: data)) != nil { continue }
            try? FileManager.default.createDirectory(at: unreadable, withIntermediateDirectories: true)
            let target = unreadable.appendingPathComponent(file.lastPathComponent)
            try? FileManager.default.removeItem(at: target)
            if (try? FileManager.default.moveItem(at: file, to: target)) == nil { try? FileManager.default.removeItem(at: file) }
        }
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
                    // The owner has ruled this is a snag: a query about it again isn't taken.
                    if claim.kind == .query, room.snags[s].overruled != nil { continue }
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
    /// A screen with one snag's box outlined and numbered, and that box cropped at full resolution:
    /// JPEG data for each, or nil if the file can't be read. Drawn in memory; nothing is written.
    public var annotate: (String, Box) -> (outlined: Data, crop: Data)? = { AgentServer.annotated($0, box: $1) }
    /// The saved jobs, or an error an agent can act on when they can't be read. Set by the store init;
    /// otherwise `book` is used.
    var load: (() throws -> JobBook)?

    public init(version: String, store: JobStore = JobStore(), inbox: ClaimInbox = ClaimInbox()) {
        self.version = version
        self.inbox = inbox
        self.book = { AgentServer.read(store) }
        self.load = { try AgentServer.load(store) }
        self.screenshot = { AgentServer.jpeg(of: $0) }
    }

    public init(version: String, inbox: ClaimInbox, book: @escaping () -> JobBook, screenshot: @escaping (String) -> Data?) {
        self.version = version; self.inbox = inbox; self.book = book; self.screenshot = screenshot
    }

    /// The saved jobs, read without touching the file. Empty if there is none yet or it can't be read.
    static func read(_ store: JobStore) -> JobBook {
        (try? load(store)) ?? JobBook()
    }

    static let unreadableJobs = "Snag's saved jobs can't be read just now, so nothing can be listed or reported. Ask the owner to open Snag, then try again."

    /// The saved jobs, read without touching the file. Empty when there is no file yet; an error when
    /// there is one that can't be read, so an agent isn't told there are no jobs when there are.
    static func load(_ store: JobStore) throws -> JobBook {
        guard FileManager.default.fileExists(atPath: store.file.path) else { return JobBook() }
        guard let data = try? Data(contentsOf: store.file), let book = try? JSONDecoder().decode(JobBook.self, from: data) else {
            throw Reply.problem(unreadableJobs)
        }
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
        return encode(image, quality: 0.82)
    }

    static func encode(_ image: CGImage, quality: Double) -> Data? {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, "public.jpeg" as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return data as Data
    }

    /// The picture the right way up (EXIF orientation applied), no larger than `edge` on its longest
    /// side, or full size for nil.
    static func oriented(_ source: CGImageSource, edge: Int?) -> CGImage? {
        let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        let width = (properties?[kCGImagePropertyPixelWidth] as? Int) ?? 0, height = (properties?[kCGImagePropertyPixelHeight] as? Int) ?? 0
        let longest = max(width, height)
        guard longest > 0 else { return CGImageSourceCreateImageAtIndex(source, 0, nil) }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: min(edge ?? longest, longest),
            kCGImageSourceCreateThumbnailWithTransform: true,
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }

    /// `image` drawn no larger than `edge` on its longest side, onto a context `draw` can add to,
    /// with the origin at the top-left.
    static func render(_ image: CGImage, edge: Int, _ draw: (CGContext, Double, Int) -> Void = { _, _, _ in }) -> CGImage? {
        let scale = min(1, Double(edge) / Double(max(image.width, image.height, 1)))
        let width = max(1, Int((Double(image.width) * scale).rounded())), height = max(1, Int((Double(image.height) * scale).rounded()))
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        draw(context, scale, height)
        return context.makeImage()
    }

    /// The screen with `box` outlined and numbered 1, sized like `jpeg(of:)`, and the box with about
    /// 15% margin cropped from the full-size file. Nil if the file can't be read.
    static func annotated(_ path: String, box: Box) -> (outlined: Data, crop: Data)? {
        guard let source = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, nil),
              let image = oriented(source, edge: nil) else { return nil }
        let full = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        // The outline is drawn on a small copy made by ImageIO, not by drawing the whole picture down.
        let small = oriented(source, edge: screenshotEdge) ?? image
        let b = box.clamped
        // In pixels, from the top-left, as the box is.
        let rect = CGRect(x: b.x * full.width, y: b.y * full.height, width: max(b.w * full.width, 1), height: max(b.h * full.height, 1))

        let outlined = render(small, edge: screenshotEdge) { context, smallScale, height in
            // Box pixels are full-size; this copy was made smaller before it was drawn.
            let scale = smallScale * Double(small.width) / Double(max(image.width, 1))
            let red = CGColor(srgbRed: 1, green: 0.16, blue: 0.24, alpha: 1)
            let edge = Double(max(context.width, context.height))
            let line = max(3, edge / 400)
            // Box from the top-left, in this context's bottom-left coordinates.
            let r = CGRect(x: rect.minX * scale, y: Double(height) - rect.maxY * scale, width: rect.width * scale, height: rect.height * scale)
            context.setStrokeColor(red)
            context.setLineWidth(line)
            context.stroke(r.insetBy(dx: -line / 2, dy: -line / 2))
            // The number, in a tag above the box's top-left corner, or just inside it if there is no room above.
            let tag = max(18, edge / 45)
            let above = r.maxY + line / 2 + tag <= Double(height)
            let x = min(max(0, r.minX - line / 2), Double(context.width) - tag)
            let y = above ? r.maxY + line / 2 : max(0, r.maxY - line / 2 - tag)
            let label = CGRect(x: x, y: y, width: tag, height: tag)
            context.setFillColor(red)
            context.fill(label)
            let font = CTFontCreateWithName("Helvetica-Bold" as CFString, tag * 0.72, nil)
            let white = CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1)
            let text = NSAttributedString(string: "1", attributes: [
                NSAttributedString.Key(kCTFontAttributeName as String): font,
                NSAttributedString.Key(kCTForegroundColorAttributeName as String): white,
            ])
            let number = CTLineCreateWithAttributedString(text)
            let bounds = CTLineGetBoundsWithOptions(number, .useGlyphPathBounds)
            context.textPosition = CGPoint(x: label.midX - bounds.width / 2 - bounds.minX, y: label.midY - bounds.height / 2 - bounds.minY)
            CTLineDraw(number, context)
        }
        let margin = rect.insetBy(dx: -max(rect.width * 0.15, 12), dy: -max(rect.height * 0.15, 12)).intersection(full).integral
        guard let outlined, let first = encode(outlined, quality: 0.85),
              let cropped = image.cropping(to: margin),
              let fitted = max(cropped.width, cropped.height) > screenshotEdge ? render(cropped, edge: screenshotEdge) : cropped,
              let crop = encode(fitted, quality: 0.9) else { return nil }
        return (first, crop)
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
        var images: [Data] = []
        var isError = false

        init(text: String, image: Data? = nil, images: [Data] = [], isError: Bool = false) {
            self.text = text; self.images = (image.map { [$0] } ?? []) + images; self.isError = isError
        }

        var json: [String: Any] {
            var content: [[String: Any]] = [["type": "text", "text": text]]
            for image in images { content.append(["type": "image", "data": image.base64EncodedString(), "mimeType": "image/jpeg"]) }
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
            "description": "The open snags on one job, screen by screen: what is wrong, how bad, where on the screenshot, and each snag's id. Each screen says what it shows (page address, size, light or dark, image size). The same fault at several sizes is listed once with all its ids. Snags you have already reported fixed are listed apart. Look at a screen with get_screenshot before changing code for it.",
            "inputSchema": [
                "type": "object",
                "properties": ["job": ["type": "string", "description": "The job's name, as list_jobs gives it. May be left out when only one job has open snags."]],
            ],
            "annotations": ["readOnlyHint": true],
        ],
        [
            "name": "get_screenshot",
            "title": "See a screen",
            "description": "The screenshot of one screen, as an image, so you can see the faults for yourself. Regions in get_snags are percentages of this image from its top-left. Give snag instead to get its screen with that snag's box outlined, and a second image of the box close up at full resolution.",
            "inputSchema": [
                "type": "object",
                "properties": [
                    "screen": ["type": "string", "description": "The screen's id, from get_snags."],
                    "snag": ["type": "string", "description": "A snag's id, from get_snags: its screen comes back with the box outlined, plus the box close up."],
                ],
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
                "required": ["snags", "note"],
            ],
            "annotations": ["destructiveHint": false, "idempotentHint": true],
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
            "annotations": ["destructiveHint": false, "idempotentHint": true],
        ],
        [
            "name": "inspect_page",
            "title": "Have a web page inspected",
            "description": "Ask Snag to capture a web page, top to bottom, and inspect it for visual faults. Returns the snags found, like get_snags. Use the address the site runs at on this Mac while you are working on it (a dev server), so fixes show. Each screen inspected is a paid call on the owner's account: a long page at two sizes can be sixteen, and both appearances double it. whole_page false takes only the first screen at each size, one call per size. Takes a minute or more; if it is still going when this returns, call wait_for_snag. A page that already has open snags is not inspected again: fix those and use look_again.",
            "inputSchema": [
                "type": "object",
                "properties": [
                    "url": ["type": "string", "description": "The page's address, e.g. http://localhost:3000/pricing."],
                    "job": ["type": "string", "description": "The job these screens belong to: an existing job's name from list_jobs, or a name for a new one (the site or project's name). Needed for a local address no job is known to run at."],
                    "sizes": ["type": "array", "items": ["type": "string", "enum": ["phone", "tablet", "desktop"]], "description": "Screen sizes to capture. Phone and desktop if left out."],
                    "whole_page": ["type": "boolean", "description": "True (the default) for top to bottom, up to eight screens a size; false for the first screen only."],
                    "appearance": ["type": "string", "enum": ["light", "dark", "both"], "description": "The look to ask the site for. Left out: the look this page was captured in before, else dark."],
                ],
                "required": ["url"],
            ],
            "annotations": ["openWorldHint": true],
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
            "annotations": ["openWorldHint": true],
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
            "annotations": ["openWorldHint": true],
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
    /// even when Snag isn't open to take it in. Throws a reply to send back when they can't be read.
    func current() throws -> JobBook {
        var now = try load?() ?? book()
        for item in inbox.pending() { now.take(item.claim) }
        return now
    }

    /// Ids as an agent may give them: one string, several in one string, or a list of strings.
    static func ids(_ value: Any?) -> [String] {
        let given: [String]
        if let text = value as? String { given = [text] } else { given = (value as? [Any] ?? []).compactMap { $0 as? String } }
        return given.flatMap { $0.split(whereSeparator: { $0 == "," || $0.isWhitespace }).map(String.init) }
            .map(ShortID.cleaned).filter { !$0.isEmpty }
    }

    func call(_ name: String, _ arguments: [String: Any]) -> Reply? {
        do {
            return try dispatch(name, arguments)
        } catch let reply as Reply {
            return reply
        } catch {
            return .problem(error.localizedDescription)
        }
    }

    func dispatch(_ name: String, _ arguments: [String: Any]) throws -> Reply? {
        switch name {
        case "list_jobs": return try listJobs()
        case "get_snags": return try getSnags(job: arguments["job"] as? String)
        case "get_screenshot": return try getScreenshot(arguments["screen"] as? String, snag: arguments["snag"] as? String)
        case "mark_fixed":
            return try markFixed(Self.ids(arguments["snags"] ?? arguments["snag"]), note: arguments["note"] as? String)
        case "query_snag":
            return try querySnag(Self.ids(arguments["snag"] ?? arguments["snags"]), reason: arguments["reason"] as? String)
        case "inspect_page":
            guard let url = (arguments["url"] as? String)?.trimmingCharacters(in: .whitespaces), !url.isEmpty else {
                return .problem("Give the page's address.")
            }
            if let problem = WebShot.addressProblem(url) { return .problem(problem) }
            let sizes = (arguments["sizes"] as? [Any])?.compactMap { $0 as? String }
            var wholePage: Bool?
            if let given = arguments["whole_page"] {
                switch given {
                case let flag as Bool: wholePage = flag
                case let text as String where ["true", "false"].contains(text.lowercased()): wholePage = text.lowercased() == "true"
                default: return .problem("whole_page is true or false.")
                }
            }
            var appearance: String?
            if let given = arguments["appearance"] {
                guard let text = given as? String, let look = WebAppearance(rawValue: text.trimmingCharacters(in: .whitespaces).lowercased()) else {
                    return .problem("appearance is light, dark or both.")
                }
                appearance = look.rawValue
            }
            return ask(AgentRequest(kind: .inspect, url: url, job: arguments["job"] as? String, sizes: sizes,
                                    wholePage: wholePage, appearance: appearance))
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
    /// it is opened once, and the request is withdrawn if nothing takes it. A "working" status the app
    /// has left untouched for `RequestBox.staleAfter` is from an app that stopped, and is said to be.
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
                    if requests.isStale(id) { return .problem(RequestBox.stopped) }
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

    /// The first eight characters of an id: short enough to read and repeat. Where two ids on one job
    /// share them, `ShortID.of(_:among:)` gives more.
    public static func short(_ id: UUID) -> String { String(id.uuidString.prefix(ShortID.minimum)).lowercased() }

    static func counts(_ job: Job) -> (open: Int, claimed: Int, queried: Int, screens: Int) {
        let snags = job.round.rooms.flatMap(\.openSnags)
        return (snags.filter(\.isUntouched).count, snags.filter(\.isClaimed).count, snags.filter(\.isQueried).count, job.round.rooms.count)
    }

    func listJobs() throws -> Reply {
        let jobs = try current().jobs.filter { !$0.isBlank }
        guard !jobs.isEmpty else { return Reply(text: "Snag has no jobs yet. The owner adds screens in the Snag app first.") }
        var lines = ["Jobs in Snag:"]
        for job in jobs {
            let count = Self.counts(job)
            var line = "- \(JobSheet.oneLine(job.displayName)): \(count.open) open \(count.open == 1 ? "snag" : "snags") on \(count.screens) \(count.screens == 1 ? "screen" : "screens")"
            if count.claimed > 0 { line += ", \(count.claimed) reported fixed and waiting for the owner" }
            if count.queried > 0 { line += ", \(count.queried) queried and waiting for the owner" }
            let waiting = job.round.rooms.filter(AgentWork.unfinished).count
            if waiting > 0 { line += ", \(waiting) still being inspected" }
            let failed = job.round.failedCount
            if failed > 0 { line += ", \(failed) couldn't be inspected" }
            if let signOff = job.round.standingSignOff { line += ", signed off by the owner on \(SignOff.day(signOff.at))" }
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

    /// What get_snags says about screens that aren't finished: still going, or failed.
    static func screenNotes(_ rooms: [Room]) -> [String] {
        var lines: [String] = []
        let waiting = rooms.filter(AgentWork.unfinished)
        if !waiting.isEmpty { lines += ["", AgentWork.stillGoing(waiting.count)] }
        let held = rooms.filter(\.isHeld)
        if !held.isEmpty { lines += ["", AgentWork.heldBack(held.count)] }
        let failed = rooms.filter(\.hasFailed)
        let screens = rooms.map(\.id)
        if !failed.isEmpty {
            lines += ["", "\(AgentWork.count(failed.count, "screen")) couldn't be inspected; the owner can retry \(failed.count == 1 ? "it" : "them") in Snag."] + failed.map { AgentWork.failedLine($0, screens: screens) }
        }
        return lines
    }

    /// Only one snag a screen, each at its own size and look: two snags on one screen with one title,
    /// or two slices of one size, are different faults and are listed apart.
    static func groupable(_ group: [(room: Room, snag: Snag)]) -> Bool {
        guard group.count > 1, Set(group.map(\.room.id)).count == group.count else { return false }
        let places = group.compactMap { $0.room.webOrigin.map { "\($0.size.rawValue) \($0.look.rawValue)" } }
        return places.count == group.count && Set(places).count == places.count
    }

    /// The same fault at several sizes of one page: open snags still to do whose screens have the
    /// same page address and whose titles match, trimmed and in any case. Display only.
    static func groupKey(_ room: Room, _ snag: Snag) -> String? {
        guard !snag.raisedByOwner, let url = room.webOrigin?.url else { return nil }
        return url + "\n" + JobSheet.oneLine(snag.title).lowercased()
    }

    func getSnags(job name: String?) throws -> Reply {
        let job = try find(name, in: current()).get()
        let rooms = job.round.rooms.filter { !$0.openSnags.isEmpty }
        let ids = job.round.rooms.flatMap(\.snags).map(\.id), screens = job.round.rooms.map(\.id)
        func short(_ id: UUID) -> String { ShortID.of(id, among: ids) }
        var lines = ["# Snag list: \(JobSheet.oneLine(job.displayName))", ""]
        lines.append("Project folder: \(job.projectFolder ?? "not chosen in Snag").")
        let house = HouseRules.lines(job.houseRules)
        if !house.isEmpty {
            lines.append("")
            lines.append("The owner's house rules for this job (what is deliberate, and how it is meant to look). The inspector goes by these; don't change the code against them:")
            lines += house.map { "- \($0)" }
            lines.append("")
        }
        let notes = Self.screenNotes(job.round.rooms)
        guard rooms.contains(where: { $0.openSnags.contains(where: \.isUntouched) }) else {
            let count = Self.counts(job)
            lines.append(count.claimed + count.queried == 0 ? "No open snags on the screens inspected."
                         : "Nothing left to do: \(count.claimed) reported fixed and \(count.queried) queried, waiting for the owner in Snag.")
            return Reply(text: (lines + notes).joined(separator: "\n"))
        }
        lines.append("Visual faults found on these screens. Regions are percentages of the screenshot, from its top-left.")

        var groups: [String: [(room: Room, snag: Snag)]] = [:]
        for room in rooms { for snag in room.openSnags where snag.isUntouched { if let key = Self.groupKey(room, snag) { groups[key, default: []].append((room, snag)) } } }
        groups = groups.filter { Self.groupable($0.value) }

        var waiting: [String] = []
        var queried: [String] = []
        for room in rooms {
            let todo = room.openSnags.filter(\.isUntouched)
            for snag in room.openSnags where snag.isClaimed {
                waiting.append("- [\(short(snag.id))] \(JobSheet.oneLine(snag.title))")
            }
            for snag in room.openSnags where snag.isQueried {
                queried.append("- [\(short(snag.id))] \(JobSheet.oneLine(snag.title)). Queried because: \(JobSheet.oneLine(snag.query ?? ""))")
            }
            guard !todo.isEmpty else { continue }
            lines += Self.heading(for: room, screens: screens)
            for snag in todo {
                defer { lines += Self.ownerNotes(for: snag) }
                guard let key = Self.groupKey(room, snag), let group = groups[key], group.count > 1 else {
                    lines.append(Self.line(for: snag, ids: ids))
                    continue
                }
                if group[0].snag.id == snag.id {
                    lines.append(Self.groupLine(group, ids: ids))
                } else {
                    lines.append("- [\(short(snag.id))] Same as [\(short(group[0].snag.id))] above.")
                }
            }
        }
        lines += notes
        if !waiting.isEmpty {
            lines += ["", "## Already reported fixed", "", "Waiting for the owner to check. Leave these alone unless asked."] + waiting
        }
        if !queried.isEmpty {
            lines += ["", "## Already queried", "", "An agent doubted these and the owner hasn't ruled yet. Don't fix or query them again."] + queried
        }
        return Reply(text: lines.joined(separator: "\n"))
    }

    /// The first words an agent is given on a snag the owner overruled its query about.
    public static let overruledLead = "The owner says this is a snag"

    /// What the owner's rulings say about an open snag, under its line: a query of the agent's they
    /// overruled, and a reported fix a look again found still there. Nothing once it is closed.
    static func ownerNotes(for snag: Snag) -> [String] {
        guard snag.status == .open else { return [] }
        var notes: [String] = []
        if let reason = snag.overruled {
            notes.append("  \(overruledLead) (you queried: \"\(JobSheet.oneLine(reason))\"). Fix it; don't query it again.")
        }
        if let seen = snag.stillThere {
            notes.append("  You reported this fixed; he still saw it on \(seenDate(seen)).")
        }
        return notes
    }

    static func seenDate(_ date: Date) -> String {
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_GB")
        format.dateFormat = "d MMMM yyyy 'at' HH:mm"
        return format.string(from: date)
    }

    /// A screen's heading as an agent is given it: its name, id, file and what it shows.
    static func heading(for room: Room, screens: [UUID] = []) -> [String] {
        let id = screens.isEmpty ? short(room.id) : ShortID.of(room.id, among: screens)
        var lines = ["", "## \(JobSheet.oneLine(room.screen ?? room.label))", "",
                     "Screen id: \(id). Screenshot file: \(room.imagePath)\(JobSheet.gone(room) ? " (screenshot gone)" : "")"]
        if let context = JobSheet.context(for: room) { lines.append(context) }
        return lines + [""]
    }

    static func line(for snag: Snag, ids: [UUID] = []) -> String {
        let id = ids.isEmpty ? short(snag.id) : ShortID.of(snag.id, among: ids)
        return "- [\(id)] **\(JobSheet.oneLine(snag.title))** (\(snag.severity.rawValue)\(JobSheet.ownerMark(snag))). \(JobSheet.detailText(snag))Region: \(JobSheet.region(snag.box))."
    }

    /// One fault seen on several screens of a page, listed once with every id and where each is.
    static func groupLine(_ group: [(room: Room, snag: Snag)], ids: [UUID]) -> String {
        let origins = group.map { $0.room.webOrigin }
        let looks = Set(origins.compactMap { $0?.look })
        var names = origins.map { origin in
            guard let origin else { return "screen" }
            return origin.size.rawValue + (looks.count > 1 ? " \(origin.look.rawValue)" : "")
        }
        if Set(names).count < names.count {
            names = zip(names, origins).map { name, origin in name + " screen \(origin?.slice ?? 1)" }
        }
        var seen: [String] = []
        for name in names where !seen.contains(name) { seen.append(name) }
        let places = seen.count > 1 ? seen.dropLast().joined(separator: ", ") + " and " + seen.last! : seen.joined()
        let first = group[0].snag
        let severity = group.contains { $0.snag.severity == .major } ? Severity.major : first.severity
        let regions = zip(names, group).map { "\($0) \(JobSheet.region($1.snag.box))" }.joined(separator: "; ")
        return "- [\(group.map { ShortID.of($0.snag.id, among: ids) }.joined(separator: ", "))] **\(JobSheet.oneLine(first.title))** (\(severity.rawValue)), seen on \(places). \(JobSheet.oneLine(first.detail)) Regions: \(regions)."
    }

    /// One screen's heading and these snags of its, as an agent is given them. `ids` and `screens`
    /// are every snag and screen id on the job, so each id shown is long enough to name one.
    static func lines(for room: Room, snags: [Snag], ids: [UUID] = [], screens: [UUID] = []) -> [String] {
        heading(for: room, screens: screens) + snags.map { line(for: $0, ids: ids) }
    }

    func getScreenshot(_ screen: String?, snag: String?) throws -> Reply {
        let wantedSnag = ShortID.cleaned(snag ?? ""), wantedScreen = ShortID.cleaned(screen ?? "")
        guard !wantedSnag.isEmpty || !wantedScreen.isEmpty else {
            return .problem("Give the screen's id, or a snag's id, from get_snags.")
        }
        let book = try current()
        let rooms = book.jobs.flatMap(\.round.rooms)
        let snags = rooms.flatMap { room in room.snags.map { (room: room, snag: $0) } }
        if !wantedSnag.isEmpty {
            let found: (room: Room, snag: Snag)
            switch ShortID.match(wantedSnag, in: snags, id: \.snag.id) {
            case .one(let match): found = match
            case .tooShort: return .problem(AgentWork.tooShort("snag", wantedSnag))
            case .none: return .problem("No snag with the id \(wantedSnag). Ids come from get_snags.")
            case .many: return .problem("More than one snag starts with \(wantedSnag). Use more of the id.")
            }
            guard let pictures = annotate(found.room.imagePath, found.snag.box) else {
                return .problem("The screenshot can't be read any more: \(found.room.imagePath)")
            }
            let text = "\(JobSheet.oneLine(found.room.screen ?? found.room.label)): [\(wantedSnag)] **\(JobSheet.oneLine(found.snag.title))**, region \(JobSheet.region(found.snag.box)). The first image is the screen with this box outlined and numbered 1; the second is the box close up at full resolution, with some margin. The full-size file is at \(found.room.imagePath)"
            return Reply(text: text, images: [pictures.outlined, pictures.crop])
        }
        let room: Room
        var lead = ""
        switch ShortID.match(wantedScreen, in: rooms, id: \.id) {
        case .one(let match): room = match
        case .tooShort: return .problem(AgentWork.tooShort("screen", wantedScreen))
        case .many: return .problem("More than one screen starts with \(wantedScreen). Use more of the id.")
        case .none:
            // A snag's id given as the screen: its screen is what was meant.
            guard case .one(let match) = ShortID.match(wantedScreen, in: snags, id: \.snag.id) else {
                return .problem("No screen with the id \(wantedScreen). Ids come from get_snags.")
            }
            room = match.room
            lead = "\(wantedScreen) is a snag's id; this is its screen (pass it as snag to have its box outlined). "
        }
        guard let image = screenshot(room.imagePath) else {
            return .problem("The screenshot can't be read any more: \(room.imagePath)")
        }
        return Reply(text: "\(lead)\(JobSheet.oneLine(room.screen ?? room.label)). The full-size file is at \(room.imagePath)", image: image)
    }

    /// The snags these ids name, and why any of them can't be acted on: already closed by the owner,
    /// too short, or matching more than one. Ids that name nothing are listed apart.
    func resolve(_ wanted: [String], in book: JobBook) -> (found: [Snag], refused: [String], unknown: [String]) {
        let all = book.jobs.flatMap(\.round.rooms).flatMap(\.snags)
        var found: [Snag] = [], refused: [String] = [], unknown: [String] = []
        for id in wanted {
            switch ShortID.match(id, in: all, id: \.id) {
            case .one(let snag):
                switch snag.status {
                case .fixed: refused.append("\(id) is already fixed: the owner closed it")
                case .notASnag: refused.append("\(id) was dismissed by the owner as not a snag; leave it")
                case .open: if !found.contains(where: { $0.id == snag.id }) { found.append(snag) }
                }
            case .tooShort: refused.append("\(id) is too short: give at least the first \(ShortID.minimum) characters, as get_snags shows them")
            case .many: refused.append("\(id) matches more than one snag: give more of the id")
            case .none: unknown.append(id)
            }
        }
        return (found, refused, unknown)
    }

    static func explain(_ refused: [String], _ unknown: [String]) -> String {
        var parts: [String] = []
        if !refused.isEmpty { parts.append("Not reported: \(refused.joined(separator: "; ")).") }
        if !unknown.isEmpty { parts.append("Not found, so not reported: \(unknown.joined(separator: ", ")). Ids come from get_snags.") }
        return parts.joined(separator: " ")
    }

    func markFixed(_ wanted: [String], note: String?) throws -> Reply {
        guard !wanted.isEmpty else { return .problem("Give the ids of the snags you fixed, from get_snags.") }
        let (found, refused, unknown) = resolve(wanted, in: try current())
        guard !found.isEmpty else {
            if refused.isEmpty { return .problem("None of those ids is an open snag: \(unknown.joined(separator: ", ")). Ids come from get_snags.") }
            return .problem(Self.explain(refused, unknown))
        }
        let words = Self.trimmed(JobSheet.oneLine(note ?? ""))
        var text: String
        if words.isEmpty {
            // No note this time: an earlier one stands, and a first report needs one.
            let noted = found.filter { !JobSheet.oneLine($0.claim ?? "").isEmpty }
            let bare = found.filter { JobSheet.oneLine($0.claim ?? "").isEmpty }
            guard !noted.isEmpty else {
                return .problem(([ "Give a note of what you changed and where, so the owner can check it. Nothing was reported."] + [Self.explain(refused, unknown)]).filter { !$0.isEmpty }.joined(separator: " "))
            }
            text = "Already reported fixed, and the earlier note is kept: \(noted.map { "\(JobSheet.oneLine($0.title)) (\(JobSheet.oneLine($0.claim ?? "")))" }.joined(separator: "; "))."
            if !bare.isEmpty {
                text += " Not reported, because a note is needed the first time: \(bare.map { ShortID.of($0.id, among: found.map(\.id)) }.joined(separator: ", "))."
            }
        } else {
            do {
                try inbox.add(Claim(snags: found.map(\.id), note: words))
            } catch {
                return .problem("Couldn't tell Snag: \(error.localizedDescription)")
            }
            text = "Reported \(found.count) fixed: \(found.map { JobSheet.oneLine($0.title) }.joined(separator: "; ")). They stay open in Snag until the owner checks them there with Look again."
        }
        let rest = Self.explain(refused, unknown)
        if !rest.isEmpty { text += " " + rest }
        return Reply(text: text)
    }

    func querySnag(_ wanted: [String], reason: String?) throws -> Reply {
        guard !wanted.isEmpty else { return .problem("Give the snag's id, from get_snags.") }
        let words = JobSheet.oneLine(reason ?? "")
        guard !words.isEmpty else { return .problem("Give the reason, so the owner can check it.") }
        let (all, refusedFirst, unknown) = resolve(wanted, in: try current())
        // The owner has ruled on these already: they are snags. Not queried again.
        let overruled = all.filter { $0.overruled != nil }
        let found = all.filter { $0.overruled == nil }
        func ruled(_ snag: Snag) -> String { Self.ownerNotes(for: snag).first?.trimmingCharacters(in: .whitespaces) ?? "" }
        let refused = refusedFirst + overruled.map { "\(ShortID.of($0.id, among: all.map(\.id))): \(ruled($0).dropLast())" }
        guard !found.isEmpty else {
            if overruled.count == 1, refusedFirst.isEmpty, unknown.isEmpty { return .problem(ruled(overruled[0])) }
            if refused.isEmpty { return .problem("\(unknown.joined(separator: ", ")) isn't an open snag. Ids come from get_snags.") }
            return .problem(Self.explain(refused, unknown))
        }
        do {
            try inbox.add(Claim(snags: found.map(\.id), note: Self.trimmed(words), kind: .query))
        } catch {
            return .problem("Couldn't tell Snag: \(error.localizedDescription)")
        }
        var text = "Queried: \(found.map { JobSheet.oneLine($0.title) }.joined(separator: "; ")). \(found.count == 1 ? "It stays" : "They stay") open in Snag, with your reason, until the owner rules. Leave the code for \(found.count == 1 ? "it" : "them") as it is."
        let rest = Self.explain(refused, unknown)
        if !rest.isEmpty { text += " " + rest }
        return Reply(text: text)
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
