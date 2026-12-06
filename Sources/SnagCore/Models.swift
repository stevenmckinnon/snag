import Foundation
import ImageIO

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

    public init(id: UUID = UUID(), title: String, detail: String, severity: Severity, box: Box, status: SnagStatus = .open,
                claim: String? = nil, query: String? = nil) {
        self.id = id; self.title = title; self.detail = detail
        self.severity = severity; self.box = box; self.status = status; self.claim = claim; self.query = query
    }

    enum CodingKeys: String, CodingKey { case id, title, detail, severity, box, status, claim, query }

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
        id = (try? c.decode(UUID.self, forKey: .id)) ?? UUID()
        detail = (try? c.decode(String.self, forKey: .detail)) ?? ""
        severity = (try? c.decode(Severity.self, forKey: .severity)) ?? .minor
        status = (try? c.decode(SnagStatus.self, forKey: .status)) ?? .open
        claim = (try? c.decodeIfPresent(String.self, forKey: .claim)) ?? nil
        query = (try? c.decodeIfPresent(String.self, forKey: .query)) ?? nil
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

    public init(id: UUID = UUID(), imagePath: String, screen: String? = nil, snags: [Snag] = [], state: State = .waiting,
                web: WebOrigin? = nil, simulator: String? = nil) {
        self.id = id; self.imagePath = imagePath; self.screen = screen; self.snags = snags; self.state = state; self.web = web
        self.simulator = simulator
    }

    enum CodingKeys: String, CodingKey { case id, imagePath, screen, snags, state, web, simulator }

    /// Where this screen can be captured again from: what was kept, or what its label gives away.
    public var webOrigin: WebOrigin? { simulator == nil ? (web ?? WebOrigin(label: label)) : nil }

    /// Forgiving: only the screenshot's path is required. A snag that can't be read is left out; a state
    /// that can't be read comes back as waiting (and the store turns that into "not inspected").
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        imagePath = try c.decode(String.self, forKey: .imagePath)
        id = (try? c.decode(UUID.self, forKey: .id)) ?? UUID()
        screen = (try? c.decodeIfPresent(String.self, forKey: .screen)) ?? nil
        snags = ((try? c.decode([Lossy<Snag>].self, forKey: .snags)) ?? []).compactMap(\.value)
        state = (try? c.decode(State.self, forKey: .state)) ?? .waiting
        web = (try? c.decodeIfPresent(WebOrigin.self, forKey: .web)) ?? nil
        simulator = (try? c.decodeIfPresent(String.self, forKey: .simulator)) ?? nil
    }

    public var label: String {
        URL(fileURLWithPath: imagePath).deletingPathExtension().lastPathComponent
    }

    public var openSnags: [Snag] { snags.filter { $0.status == .open } }

    public var hasFailed: Bool {
        if case .failed = state { return true }
        return false
    }
}

public struct WalkRound: Codable, Equatable, Sendable {
    public var startedAt: Date
    public var rooms: [Room]
    /// When the owner signed it off. Kept between launches; only counts while `canSignOff` still holds.
    public var signedOffAt: Date?

    public init(startedAt: Date = Date(), rooms: [Room] = [], signedOffAt: Date? = nil) {
        self.startedAt = startedAt; self.rooms = rooms; self.signedOffAt = signedOffAt
    }

    enum CodingKeys: String, CodingKey { case startedAt, rooms, signedOffAt }

    /// Forgiving: a room that can't be read is left out rather than losing the whole walk-round.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        startedAt = (try? c.decode(Date.self, forKey: .startedAt)) ?? Date()
        rooms = ((try? c.decode([Lossy<Room>].self, forKey: .rooms)) ?? []).compactMap(\.value)
        signedOffAt = (try? c.decodeIfPresent(Date.self, forKey: .signedOffAt)) ?? nil
    }

    public var openCount: Int { rooms.reduce(0) { $0 + $1.openSnags.count } }
    public var inspectedCount: Int { rooms.filter { $0.state == .done }.count }
    public var isInspecting: Bool { rooms.contains { $0.state == .inspecting || $0.state == .waiting } }
    public var failedCount: Int { rooms.filter(\.hasFailed).count }

    /// Every room looked at and nothing left open.
    public var canSignOff: Bool {
        !rooms.isEmpty && rooms.allSatisfy { $0.state == .done } && openCount == 0
    }

    /// Signed off, and nothing has been added, reopened or re-inspected since.
    public var isSignedOff: Bool { signedOffAt != nil && canSignOff }
}

/// Decodes an element if it can, and stands in for it as nil if it can't, so one bad entry in a list
/// doesn't sink the rest.
struct Lossy<Value: Decodable>: Decodable {
    var value: Value?
    init(from decoder: Decoder) throws { value = try? Value(from: decoder) }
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
