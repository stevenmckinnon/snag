import Foundation
import ImageIO
import CryptoKit

/// Where a snag is on the screenshot, as fractions of its width and height (origin top-left).
public struct Box: Codable, Equatable, Sendable {
    public var x: Double
    public var y: Double
    public var w: Double
    public var h: Double

    public init(x: Double, y: Double, w: Double, h: Double) {
        self.x = x; self.y = y; self.w = w; self.h = h
    }

    /// The model's boxes are estimates and sometimes spill past the edge. Keep them on the picture.
    public var clamped: Box {
        func unit(_ v: Double) -> Double { v.isFinite ? min(max(v, 0), 1) : 0 }
        let cx = unit(x), cy = unit(y)
        return Box(x: cx, y: cy, w: min(unit(w), 1 - cx), h: min(unit(h), 1 - cy))
    }

    public var centre: (x: Double, y: Double) { (x + w / 2, y + h / 2) }

    /// The whole screenshot: where a snag goes that the owner raised without pointing at a place.
    public static let whole = Box(x: 0, y: 0, w: 1, h: 1)

    /// Covers the whole screenshot, so it says nothing about where.
    public var isWhole: Bool { x <= 0 && y <= 0 && w >= 1 && h >= 1 }

    /// A small box centred on a point the owner picked (fractions of the width and height, from the
    /// top-left), kept on the picture.
    public static func around(x: Double, y: Double, size: Double = 0.06) -> Box {
        func unit(_ v: Double) -> Double { v.isFinite ? min(max(v, 0), 1) : 0.5 }
        let half = size / 2
        let left = min(max(unit(x) - half, 0), 1 - size), top = min(max(unit(y) - half, 0), 1 - size)
        return Box(x: left, y: top, w: size, h: size).clamped
    }
}

public enum Severity: String, Codable, Sendable {
    /// Would hold up a release.
    case major
    /// Worth fixing, wouldn't stop you shipping.
    case minor
}

public enum SnagStatus: String, Codable, Sendable {
    case open
    /// The owner said this isn't a fault. Remembered, so the inspector stops raising its like.
    case notASnag
    case fixed
}

public struct Snag: Codable, Identifiable, Equatable, Sendable {
    public var id: UUID
    public var title: String
    public var detail: String
    public var severity: Severity
    public var box: Box
    public var status: SnagStatus
    /// Set when a coding agent has said it fixed this, with what it says it changed (which may be
    /// nothing). The snag stays open until the owner, or a look again, agrees.
    public var claim: String?
    /// Set when a coding agent doubts this is a snag, with its reason. The agent can only ask: the snag
    /// stays open, and nothing is learned from it, until the owner rules.
    public var query: String?
    /// Set when the owner ruled "Still a snag" on an agent's query: the reason the agent gave, so the
    /// agent is told the owner has ruled and doesn't query it again. Cleared once it is fixed or dismissed.
    public var overruled: String?
    /// Set when a look again found it still there after an agent reported it fixed: when he saw it.
    /// Cleared once it is fixed or dismissed.
    public var stillThere: Date?
    /// The owner wrote it in themselves (he missed it). It is on the list like any other snag, but it
    /// is never sent to him: not in an inspection, not in a look again, not on the "not a snag" list.
    public var raisedByOwner: Bool
    /// Which line of the owner's list he raised it under ("Spacing", "Alignment"), in his words, or
    /// "Other". Nil for one raised before he was asked, one the owner wrote in, or a list with no names.
    public var kind: String?

    public init(id: UUID = UUID(), title: String, detail: String, severity: Severity, box: Box, status: SnagStatus = .open,
                claim: String? = nil, query: String? = nil, overruled: String? = nil, stillThere: Date? = nil,
                raisedByOwner: Bool = false, kind: String? = nil) {
        self.id = id; self.title = title; self.detail = detail
        self.severity = severity; self.box = box; self.status = status; self.claim = claim; self.query = query
        self.overruled = overruled; self.stillThere = stillThere; self.raisedByOwner = raisedByOwner
        self.kind = kind
    }

    enum CodingKeys: String, CodingKey { case id, title, detail, severity, box, status, claim, query, overruled, stillThere, raisedByOwner, kind }

    /// Open, and he can check it on a look again: one he raised, not one the owner wrote in.
    public var isCheckable: Bool { status == .open && !raisedByOwner }

    /// Open, and the owner has overruled an agent's query about it.
    public var isOverruled: Bool { status == .open && overruled != nil }

    /// Open, and an agent has asked whether it is a snag at all.
    public var isQueried: Bool { status == .open && query != nil }
    /// Open, and no agent has said anything about it: still to be dealt with.
    public var isUntouched: Bool { status == .open && claim == nil && query == nil }

    /// Open, and an agent says it has fixed it.
    public var isClaimed: Bool { status == .open && claim != nil }

    /// Forgiving, so a walk-round saved by an older or newer Snag still opens. An unknown severity reads
    /// as minor and an unknown status as open, rather than losing the snag.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        title = try c.decode(String.self, forKey: .title)
        box = try c.decode(Box.self, forKey: .box)
        id = c.lenient(UUID.self, .id, or: UUID(), decoder)
        detail = c.lenient(String.self, .detail, or: "", decoder)
        severity = c.lenient(Severity.self, .severity, or: .minor, decoder)
        status = c.lenient(SnagStatus.self, .status, or: .open, decoder)
        claim = c.lenientOptional(String.self, .claim, decoder)
        query = c.lenientOptional(String.self, .query, decoder)
        overruled = c.lenientOptional(String.self, .overruled, decoder)
        stillThere = c.lenientOptional(Date.self, .stillThere, decoder)
        raisedByOwner = c.lenient(Bool.self, .raisedByOwner, or: false, decoder)
        kind = c.lenientOptional(String.self, .kind, decoder)
    }

    /// The owner's mark is written only when set, so a snag he raised is saved as it always was.
    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(title, forKey: .title)
        try c.encode(detail, forKey: .detail)
        try c.encode(severity, forKey: .severity)
        try c.encode(box, forKey: .box)
        try c.encode(status, forKey: .status)
        try c.encodeIfPresent(claim, forKey: .claim)
        try c.encodeIfPresent(query, forKey: .query)
        try c.encodeIfPresent(overruled, forKey: .overruled)
        try c.encodeIfPresent(stillThere, forKey: .stillThere)
        if raisedByOwner { try c.encode(true, forKey: .raisedByOwner) }
        try c.encodeIfPresent(kind, forKey: .kind)
    }

    /// What was said to an agent about it no longer applies once it is closed.
    public mutating func tidyNotes() {
        guard status != .open else { return }
        overruled = nil
        stillThere = nil
    }
}

/// One screenshot on the walk-round.
public struct Room: Codable, Identifiable, Equatable, Sendable {
    public enum State: Codable, Equatable, Sendable {
        case waiting
        case inspecting
        case done
        case failed(String)
    }

    public var id: UUID
    public var imagePath: String
    /// What the inspector says the screen is ("iPad, Live TV channel grid").
    public var screen: String?
    public var snags: [Snag]
    public var state: State
    /// Set on a web capture: where it came from, so a look again can take the same view afresh.
    public var web: WebOrigin?
    /// Set on a screen he captured from a simulator for an agent: the device's name, so a look again
    /// can capture that device afresh once the agent has put the screen back up.
    public var simulator: String?
    /// Waiting, and held back by the owner (Stop inspecting, or "Not now" on the cost): the queue
    /// skips it until they carry on. Kept with the screen, so a relaunch doesn't start it either.
    public var held: Bool = false
    /// The fingerprint (`FilePrint`) of the picture as he last looked at it. A look again that would
    /// only re-read the same unchanged file is refused before any call. Nil for screens from before.
    public var inspectedPrint: String?

    public init(id: UUID = UUID(), imagePath: String, screen: String? = nil, snags: [Snag] = [], state: State = .waiting,
                web: WebOrigin? = nil, simulator: String? = nil, held: Bool = false, inspectedPrint: String? = nil) {
        self.id = id; self.imagePath = imagePath; self.screen = screen; self.snags = snags; self.state = state; self.web = web
        self.simulator = simulator; self.held = held; self.inspectedPrint = inspectedPrint
    }

    enum CodingKeys: String, CodingKey { case id, imagePath, screen, snags, state, web, simulator, held, inspectedPrint }

    /// Waiting its turn and not held back: the next free place takes it.
    public var isQueued: Bool { state == .waiting && !held }
    /// Held back by the owner and not started.
    public var isHeld: Bool { state == .waiting && held }

    /// Where this screen can be captured again from: what was kept, or what its label gives away.
    public var webOrigin: WebOrigin? { simulator == nil ? (web ?? WebOrigin(label: label)) : nil }

    /// Forgiving: only the screenshot's path is required. A snag that can't be read is left out; a state
    /// that can't be read comes back as waiting (and the store turns that into "not inspected").
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        imagePath = try c.decode(String.self, forKey: .imagePath)
        id = c.lenient(UUID.self, .id, or: UUID(), decoder)
        screen = c.lenientOptional(String.self, .screen, decoder)
        snags = c.lenientList(Snag.self, .snags, decoder)
        state = c.lenient(State.self, .state, or: .waiting, decoder)
        web = c.lenientOptional(WebOrigin.self, .web, decoder)
        simulator = c.lenientOptional(String.self, .simulator, decoder)
        held = c.lenient(Bool.self, .held, or: false, decoder)
        inspectedPrint = c.lenientOptional(String.self, .inspectedPrint, decoder)
    }

    /// Closed snags lose what was said to an agent about them.
    public mutating func tidyNotes() {
        for index in snags.indices { snags[index].tidyNotes() }
    }

    public var label: String {
        URL(fileURLWithPath: imagePath).deletingPathExtension().lastPathComponent
    }

    public var openSnags: [Snag] { snags.filter { $0.status == .open } }
    /// The open snags he can check on a look again: not the ones the owner wrote in.
    public var checkableSnags: [Snag] { snags.filter(\.isCheckable) }
    /// A snag's number on its screen: where it is among all the screen's snags, from 1, closed ones
    /// included, so its number never changes as others are ruled on. The app, the copied list and the
    /// report all go by this. Nil when it isn't on this screen.
    public func number(of snag: Snag.ID) -> Int? {
        snags.firstIndex { $0.id == snag }.map { $0 + 1 }
    }

    /// The snags the owner wrote in, open or closed. A fresh inspection keeps them.
    public var ownerSnags: [Snag] { snags.filter(\.raisedByOwner) }

    public var hasFailed: Bool {
        if case .failed = state { return true }
        return false
    }
}

public struct WalkRound: Codable, Equatable, Sendable {
    public var startedAt: Date
    public var rooms: [Room]
    /// The owner's sign-off: when, and what the list held then. Kept between launches; only counts
    /// while `canSignOff` still holds, and dropped by anything that leaves something open again.
    public var signOff: SignOff?

    public init(startedAt: Date = Date(), rooms: [Room] = [], signOff: SignOff? = nil) {
        self.startedAt = startedAt; self.rooms = rooms; self.signOff = signOff
    }

    /// Signed off at `signedOffAt` (nil: not signed off), counted from these screens as they are.
    public init(startedAt: Date = Date(), rooms: [Room] = [], signedOffAt: Date?) {
        self.init(startedAt: startedAt, rooms: rooms)
        self.signedOffAt = signedOffAt
    }

    /// When the owner signed it off. Setting a date records the counts as the screens are now.
    public var signedOffAt: Date? {
        get { signOff?.at }
        set { signOff = newValue.map { SignOff(at: $0, counting: self) } }
    }

    enum CodingKeys: String, CodingKey { case startedAt, rooms, signedOffAt, signOff }

    /// Forgiving: a room that can't be read is left out rather than losing the whole walk-round. A
    /// file from before sign-offs were records has only the date: its counts are unknown.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        startedAt = c.lenient(Date.self, .startedAt, or: Date(), decoder)
        rooms = c.lenientList(Room.self, .rooms, decoder)
        signOff = c.lenientOptional(SignOff.self, .signOff, decoder)
            ?? c.lenientOptional(Date.self, .signedOffAt, decoder).map { SignOff(at: $0) }
    }

    /// The date is written on its own as well, so an older Snag still reads the sign-off.
    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(startedAt, forKey: .startedAt)
        try c.encode(rooms, forKey: .rooms)
        try c.encodeIfPresent(signOff?.at, forKey: .signedOffAt)
        try c.encodeIfPresent(signOff, forKey: .signOff)
    }

    public var openCount: Int { rooms.reduce(0) { $0 + $1.openSnags.count } }
    public var inspectedCount: Int { rooms.filter { $0.state == .done }.count }
    /// Something is being looked at or is queued to be. Screens the owner has held back don't count.
    public var isInspecting: Bool { rooms.contains { $0.state == .inspecting || $0.isQueued } }
    /// Screens the owner has held back (Stop inspecting, or "Not now" on the cost).
    public var heldCount: Int { rooms.filter(\.isHeld).count }
    public var failedCount: Int { rooms.filter(\.hasFailed).count }

    /// Every room looked at and nothing left open.
    public var canSignOff: Bool {
        !rooms.isEmpty && rooms.allSatisfy { $0.state == .done } && openCount == 0
    }

    /// Signed off, and nothing has been added, reopened or re-inspected since.
    public var isSignedOff: Bool { signOff != nil && canSignOff }

    /// The sign-off, while it still stands.
    public var standingSignOff: SignOff? { isSignedOff ? signOff : nil }
}

/// Decodes an element if it can, and stands in for it as nil if it can't, so one bad entry in a list
/// doesn't sink the rest. One left out is noted in the decoder's `LoadReport`, if it has one.
struct Lossy<Value: Decodable>: Decodable {
    var value: Value?
    init(from decoder: Decoder) throws {
        do {
            value = try Value(from: decoder)
        } catch {
            value = nil
            decoder.noteLoss("an entry couldn't be read")
        }
    }
}

/// What a forgiving decode had to leave out or stand in for. A file that lost anything is kept aside
/// before it is saved over, so what couldn't be read this time isn't gone for good. Put one in the
/// decoder's `userInfo` under `LoadReport.key`.
public final class LoadReport: @unchecked Sendable {
    public static let key = CodingUserInfoKey(rawValue: "snag.loadReport")!
    private let lock = NSLock()
    private var _notes: [String] = []

    public init() {}

    /// Where each loss was, and what it was.
    public var notes: [String] { lock.withLock { _notes } }
    public var lostAnything: Bool { lock.withLock { !_notes.isEmpty } }

    func note(_ what: String) { lock.withLock { _notes.append(what) } }

    /// A decoder that notes into this report.
    public func decoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.userInfo[LoadReport.key] = self
        return decoder
    }
}

extension Decoder {
    func noteLoss(_ what: String) {
        guard let report = userInfo[LoadReport.key] as? LoadReport else { return }
        let path = codingPath.map { $0.intValue.map(String.init) ?? $0.stringValue }.joined(separator: ".")
        report.note(path.isEmpty ? what : "\(path): \(what)")
    }
}

extension KeyedDecodingContainer {
    /// The value at `key`, or `fallback` when it is absent or null (a file from an older Snag). A value
    /// that is there but can't be read also gives `fallback`, and is noted as lost.
    func lenient<T: Decodable>(_ type: T.Type, _ key: Key, or fallback: @autoclosure () -> T, _ decoder: Decoder) -> T {
        guard contains(key), (try? decodeNil(forKey: key)) != true else { return fallback() }
        do {
            return try decode(T.self, forKey: key)
        } catch {
            decoder.noteLoss("\(key.stringValue) couldn't be read")
            return fallback()
        }
    }

    func lenientOptional<T: Decodable>(_ type: T.Type, _ key: Key, _ decoder: Decoder) -> T? {
        lenient(T?.self, key, or: nil, decoder)
    }

    /// A list where each entry is read on its own: one that can't be read is left out and noted, and
    /// a list that isn't a list at all gives none and is noted.
    func lenientList<T: Decodable>(_ type: T.Type, _ key: Key, _ decoder: Decoder) -> [T] {
        lenient([Lossy<T>].self, key, or: [], decoder).compactMap(\.value)
    }
}

public enum ImageFiles {
    public static let extensions: Set<String> = ["png", "jpg", "jpeg", "heic", "heif", "webp", "gif", "tiff", "tif"]

    /// What Claude Code's Read tool shows as a picture. Anything else (HEIC, TIFF) it refuses as a binary
    /// file, and the inspector then reports a clean screen it never saw. Checked against Claude Code 2.1.337.
    public static let readableByClaude: Set<String> = ["png", "jpg", "jpeg", "webp", "gif"]

    public static func isImage(_ url: URL) -> Bool {
        extensions.contains(url.pathExtension.lowercased())
    }

    /// What a drop or a pick turned up.
    public struct Intake: Equatable, Sendable {
        /// In walk-round order: files as given, each folder's contents sorted by path.
        public var images: [URL]
        /// Files that aren't screenshots, left out.
        public var notImages: Int
        /// The search stopped at `maxFiles`, so a huge folder can't hang the app.
        public var stoppedEarly: Bool

        public init(images: [URL] = [], notImages: Int = 0, stoppedEarly: Bool = false) {
            self.images = images; self.notImages = notImages; self.stoppedEarly = stoppedEarly
        }
    }

    /// Files as given; folders and the folders inside them, without hidden files or the insides of
    /// packages. Each folder's screenshots are sorted by path so a walk-round reads in order.
    public static func gather(from urls: [URL], maxFiles: Int = 10_000) -> Intake {
        let fm = FileManager.default
        var intake = Intake()
        var counted = 0
        for url in urls {
            if counted >= maxFiles { intake.stoppedEarly = true; break }
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: url.path, isDirectory: &isDir) else { continue }
            let isPackage = (try? url.resourceValues(forKeys: [.isPackageKey]))?.isPackage ?? false
            guard isDir.boolValue, !isPackage else {
                counted += 1
                if isImage(url) { intake.images.append(url.standardizedFileURL) } else { intake.notImages += 1 }
                continue
            }
            let root = url.resolvingSymlinksInPath()
            guard let walker = fm.enumerator(at: root, includingPropertiesForKeys: [.isDirectoryKey],
                                             options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { continue }
            var inside: [URL] = []
            for case let file as URL in walker {
                var fileIsDir: ObjCBool = false
                guard fm.fileExists(atPath: file.path, isDirectory: &fileIsDir), !fileIsDir.boolValue else { continue }
                if counted >= maxFiles { intake.stoppedEarly = true; break }
                counted += 1
                if isImage(file) { inside.append(file) } else { intake.notImages += 1 }
            }
            intake.images += inside.sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
        }
        return intake
    }

    /// Files as given; folders and their subfolders. Sorted by name within each folder.
    public static func collect(from urls: [URL]) -> [URL] {
        gather(from: urls).images
    }

    /// Ways of naming the same file: its tidied path, its path with links resolved, and (while it exists)
    /// its volume and file number, which also catches a symlink, a hard link or a different letter case.
    public static func keys(for path: String) -> Set<String> {
        let url = URL(fileURLWithPath: path)
        var keys: Set<String> = [url.standardizedFileURL.path, url.resolvingSymlinksInPath().path]
        var info = stat()
        if stat(path, &info) == 0 { keys.insert("file \(info.st_dev):\(info.st_ino)") }
        return keys
    }

    // MARK: Making a copy Claude can read

    public enum Problem: Error, LocalizedError, Equatable {
        case gone(String)
        case unconvertible(String)

        public var errorDescription: String? {
            switch self {
            case .gone(let name): return "The screenshot \(name) isn't there any more. Remove it from the walk-round, or add it again."
            case .unconvertible(let name): return "Couldn't read \(name) as a picture. Save it as a PNG and add it again."
            }
        }
    }

    /// Runs `body` with a path Claude Code can read: the file itself, or for HEIC and TIFF a PNG copy in a
    /// temporary folder that's removed afterwards. Throws `.gone` without calling `body` if the file has
    /// gone, so nothing is charged for a screenshot that isn't there.
    public static func withReadableCopy<T>(of path: String, _ body: (String) async throws -> T) async throws -> T {
        let url = URL(fileURLWithPath: path)
        guard FileManager.default.fileExists(atPath: path) else { throw Problem.gone(url.lastPathComponent) }
        guard !readableByClaude.contains(url.pathExtension.lowercased()) else { return try await body(path) }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("snag-readable-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let copy = folder.appendingPathComponent(url.deletingPathExtension().lastPathComponent + ".png")
        try pngCopy(of: url, to: copy)
        return try await body(copy.path)
    }

    static func pngCopy(of source: URL, to target: URL) throws {
        try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        guard let input = CGImageSourceCreateWithURL(source as CFURL, nil),
              let image = CGImageSourceCreateImageAtIndex(input, 0, nil),
              let output = CGImageDestinationCreateWithURL(target as CFURL, "public.png" as CFString, 1, nil) else {
            throw Problem.unconvertible(source.lastPathComponent)
        }
        CGImageDestinationAddImage(output, image, nil)
        guard CGImageDestinationFinalize(output) else { throw Problem.unconvertible(source.lastPathComponent) }
    }
}

/// What happens when screenshots are added: which go on, and what's left out and why.
public struct AddPlan: Equatable, Sendable {
    /// Paths to add, in order.
    public var paths: [String]
    /// Already on the walk-round, or given twice.
    public var duplicates: Int
    /// Over the limit for one go.
    public var overLimit: Int
    public var notImages: Int
    public var stoppedEarly: Bool
    public var limit: Int?

    /// A plain note for the owner, or nil when everything they gave went on.
    public var message: String? { message(next: nil) }

    /// The same, with `next` saying how to add what the limit held back, in place of "Add the same
    /// files again…" (a web capture's files weren't chosen by the owner).
    public func message(next: String?) -> String? {
        var left: [String] = []
        if duplicates > 0 { left.append("\(count(duplicates, "screenshot")) already on the walk-round") }
        if notImages > 0 { left.append("\(count(notImages, "file")) that \(notImages == 1 ? "isn't a screenshot" : "aren't screenshots")") }

        if paths.isEmpty {
            if notImages > 0 && duplicates == 0 {
                return "Nothing added: no screenshots there. Snag takes PNG, JPEG, HEIC, WebP, GIF and TIFF files."
            }
            if duplicates > 0 && notImages == 0 {
                return "Nothing added: \(duplicates == 1 ? "that screenshot is" : "those screenshots are") already on the walk-round."
            }
            if left.isEmpty { return "Nothing added: there are no screenshots there." }
            return "Nothing added. Left out \(left.joined(separator: " and "))."
        }
        var text = ""
        if overLimit > 0, let limit {
            text = "Added the first \(paths.count) of \(paths.count + overLimit) screenshots: he takes \(limit) in one go (change it in Settings). " + (next ?? "Add the same files again for the next \(min(limit, overLimit)).")
        }
        if !left.isEmpty {
            text += (text.isEmpty ? "Added \(count(paths.count, "screenshot")). " : " ") + "Left out \(left.joined(separator: " and "))."
        }
        if stoppedEarly {
            text += (text.isEmpty ? "Added \(count(paths.count, "screenshot")). " : " ") + "Stopped looking after 10,000 files; add smaller folders for the rest."
        }
        return text.isEmpty ? nil : text
    }

    private func count(_ n: Int, _ noun: String) -> String { "\(n) \(noun)\(n == 1 ? "" : "s")" }
}

public extension WalkRound {
    /// Which of these screenshots to add: not ones already on the walk-round (by any spelling of their
    /// path, or through a link), not the same one twice, and no more than `limit` in one go.
    func plan(adding intake: ImageFiles.Intake, limit: Int? = nil,
              keys: (String) -> Set<String> = ImageFiles.keys(for:)) -> AddPlan {
        var known = Set(rooms.flatMap { keys($0.imagePath) })
        var fresh: [String] = []
        var duplicates = 0
        for url in intake.images {
            let path = url.path
            let these = keys(path)
            if !these.isDisjoint(with: known) { duplicates += 1; continue }
            known.formUnion(these)
            fresh.append(path)
        }
        let cap = limit.map { max($0, 1) }
        let kept = cap.map { Array(fresh.prefix($0)) } ?? fresh
        return AddPlan(paths: kept, duplicates: duplicates, overLimit: fresh.count - kept.count,
                       notImages: intake.notImages, stoppedEarly: intake.stoppedEarly, limit: cap)
    }
}

/// A fingerprint of a picture file's exact bytes, small enough to keep on its screen. Unlike the
/// change detector's `Fingerprint`, which is a 32 by 32 grey thumbnail made to ignore small changes,
/// this changes with any change to the file, so a two-pixel fix is never taken for "the same".
public enum FilePrint {
    /// "sha256:…" for the file as it is now. Nil if it can't be read.
    public static func of(_ path: String) -> String? {
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: path), options: .mappedIfSafe) else { return nil }
        return "sha256:" + SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}

/// Why a look again would be a paid call that can't tell anybody anything.
public enum LookAgain {
    public static let unchanged = "This picture hasn't changed since he looked. Save a new screenshot over it, or add the new one."
    public static let notShowing = "Put this screen back up in the watched window, then click him."
    /// The same, as he says them himself in his speech bubble.
    public static let unchangedSaid = "This picture hasn't changed since I looked. Save a new screenshot over it, or add the new one."
    public static let notShowingSaid = "Put this screen back up in the watched window, then click me."

    /// A refusal in his own voice, for his speech bubble. Anything else is given as it is.
    public static func said(_ refusal: String) -> String {
        switch refusal {
        case unchanged: return unchangedSaid
        case notShowing: return notShowingSaid
        default: return refusal
        }
    }

    /// The refusal for re-reading `room`'s own file, or nil when it is worth a call: the file has
    /// changed since he looked, or there is no fingerprint to go by (a screen from before they were
    /// kept). `currentPrint` is `FilePrint.of(room.imagePath)` now. `watched`: the screen came from the
    /// watched window but isn't the one showing, so the way to a new picture is to put it back up.
    public static func refusal(for room: Room, currentPrint: String?, watched: Bool) -> String? {
        guard let kept = room.inspectedPrint, let now = currentPrint, kept == now else { return nil }
        return watched ? notShowing : unchanged
    }
}

/// How many more screenshots a capture may take. Nil limit: as many as it finds.
public struct CaptureBudget: Equatable, Sendable {
    public let limit: Int?
    public private(set) var taken = 0

    public init(limit: Int?) { self.limit = limit.map { max($0, 0) } }

    /// How many more may be taken. Nil when there is no limit.
    public var left: Int? { limit.map { max($0 - taken, 0) } }
    /// True once the limit is reached: the capture stops.
    public var isSpent: Bool { left == 0 }

    /// The first of these that still fit.
    public func fitting<T>(_ wanted: [T]) -> [T] {
        guard let left else { return wanted }
        return Array(wanted.prefix(left))
    }

    public mutating func took(_ count: Int = 1) { taken += max(count, 0) }
}

public extension ImageFiles {
    /// Write a picture as a PNG. Safe off the main thread.
    static func writePNG(_ image: CGImage, to file: URL) throws {
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        let partial = file.deletingLastPathComponent().appendingPathComponent(".\(file.lastPathComponent).\(UUID().uuidString).partial")
        guard let output = CGImageDestinationCreateWithURL(partial as CFURL, "public.png" as CFString, 1, nil) else {
            throw Problem.unconvertible(file.lastPathComponent)
        }
        CGImageDestinationAddImage(output, image, nil)
        guard CGImageDestinationFinalize(output) else {
            try? FileManager.default.removeItem(at: partial)
            throw Problem.unconvertible(file.lastPathComponent)
        }
        if FileManager.default.fileExists(atPath: file.path) { try? FileManager.default.removeItem(at: file) }
        try FileManager.default.moveItem(at: partial, to: file)
    }
}

// MARK: Moving about with the keyboard

public extension WalkRound {
    /// The open snag after (or before) `current` on its screen, carrying on to the next (or previous)
    /// screen that has any, round to the start again. With nothing selected, the first (or last) open
    /// snag from `room` on, or from the top. Nil when nothing is open anywhere.
    func neighbourSnag(of current: (room: Room.ID, snag: Snag.ID?)?, forward: Bool) -> (room: Room.ID, snag: Snag.ID)? {
        let flat: [(room: Room.ID, snag: Snag.ID)] = rooms.flatMap { room in room.openSnags.map { (room.id, $0.id) } }
        guard !flat.isEmpty else { return nil }
        guard let current else { return forward ? flat.first : flat.last }
        if let snag = current.snag, let at = flat.firstIndex(where: { $0.room == current.room && $0.snag == snag }) {
            let next = (at + (forward ? 1 : -1) + flat.count) % flat.count
            return flat[next]
        }
        // No snag of this screen's selected (or it's closed now): start from this screen.
        guard let roomIndex = rooms.firstIndex(where: { $0.id == current.room }) else { return forward ? flat.first : flat.last }
        let order = forward
            ? Array(rooms[roomIndex...]) + Array(rooms[..<roomIndex])
            : Array(rooms[...roomIndex].reversed()) + Array(rooms[(roomIndex + 1)...].reversed())
        for room in order {
            let open = room.openSnags
            if let pick = forward ? open.first : open.last { return (room.id, pick.id) }
        }
        return nil
    }

    /// The screen after (or before) `current`, round to the start again. The first (or last) with none.
    func neighbourRoom(of current: Room.ID?, forward: Bool) -> Room.ID? {
        guard !rooms.isEmpty else { return nil }
        guard let current, let at = rooms.firstIndex(where: { $0.id == current }) else {
            return forward ? rooms.first?.id : rooms.last?.id
        }
        return rooms[(at + (forward ? 1 : -1) + rooms.count) % rooms.count].id
    }
}

public extension Room {
    /// After a look again: an agent's "fixed" on a snag he still sees no longer stands. It goes back
    /// on the agent's list, marked with when he saw it. Returns how many.
    mutating func disproveClaims(among asked: [Snag.ID], at date: Date = Date()) -> Int {
        var withdrawn = 0
        for index in snags.indices where asked.contains(snags[index].id) && snags[index].isClaimed {
            snags[index].claim = nil
            snags[index].stillThere = date
            withdrawn += 1
        }
        return withdrawn
    }
}
