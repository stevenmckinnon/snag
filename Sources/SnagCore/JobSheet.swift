import Foundation
import ImageIO

/// The open snags, written for a coding agent to pick up and fix.
public enum JobSheet {
    /// `job` is the app or site these screens are from, named in the heading so the reader can tell
    /// straight away if it has been handed the wrong project's list. `houseRules` are the owner's word
    /// on what is deliberate on that job (`Job.houseRules`), listed so the agent doesn't "fix" them.
    public static func markdown(for round: WalkRound, job: String? = nil, houseRules: String? = nil) -> String {
        let rooms = round.rooms.filter { !$0.openSnags.isEmpty }
        guard !rooms.isEmpty else { return "No open snags." }

        var lines = [
            job.map { "# Snag list: \(oneLine($0))" } ?? "# Snag list",
            "",
            "Visual faults found on a walk-round of the app. Fix each one.",
            "Regions are percentages of the screenshot, from the top-left.",
        ]
        let house = HouseRules.lines(houseRules)
        if !house.isEmpty {
            lines += ["", "## House rules", "", "The owner says these are deliberate; don't change them:"] + house.map { "- \($0)" }
        }
        let ids = round.rooms.flatMap(\.snags).map(\.id)
        for room in rooms {
            lines += ["", "## \(oneLine(room.screen ?? room.label))", "", "Screenshot: \(room.imagePath)\(gone(room) ? " (screenshot gone)" : "")"]
            if let context = context(for: room) { lines.append(context) }
            lines.append("")
            // Numbered as on the screen in the app (`Room.number(of:)`), closed ones counted.
            for snag in room.openSnags {
                let number = room.number(of: snag.id) ?? 0
                lines.append("\(number). **\(oneLine(snag.title))** (\(snag.severity.rawValue)\(ownerMark(snag))). \(detailText(snag))Region: \(region(snag.box)). Id \(ShortID.of(snag.id, among: ids)).")
            }
        }
        lines += ["", "List which you fixed and which you left, with the reason."]
        return lines.joined(separator: "\n")
    }

    /// The same for one job: its name and house rules go with its snags.
    public static func markdown(for job: Job) -> String {
        markdown(for: job.round, job: job.name.isEmpty ? nil : job.name, houseRules: job.houseRules)
    }

    /// The model's words on one line, so a stray line break can't split a numbered item or start a heading.
    static func oneLine(_ text: String) -> String {
        text.components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }.joined(separator: " ")
    }

    static func percent(_ fraction: Double) -> String {
        "\(Int((fraction * 100).rounded()))%"
    }

    /// ", raised by the owner" after the severity, for a snag the owner wrote in.
    static func ownerMark(_ snag: Snag) -> String {
        snag.raisedByOwner ? ", \(OwnerSnag.mark.lowercased())" : ""
    }

    /// The detail on one line with a space after it, or nothing when there is none (an owner's snag
    /// may have no detail).
    static func detailText(_ snag: Snag) -> String {
        let detail = oneLine(snag.detail)
        return detail.isEmpty ? "" : detail + " "
    }

    static func region(_ box: Box) -> String {
        if box.isWhole { return "the whole screen" }
        return "x \(percent(box.x)), y \(percent(box.y)), \(percent(box.w)) wide, \(percent(box.h)) tall"
    }

    // MARK: What the screenshot is of

    /// True when the screenshot file isn't there any more.
    static func gone(_ room: Room) -> Bool { !FileManager.default.fileExists(atPath: room.imagePath) }

    /// The screenshot's size in pixels, read from the file's header without decoding it. Nil if it can't be read.
    public static func pixelSize(of path: String) -> (width: Int, height: Int)? {
        guard let source = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = (properties[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue,
              let height = (properties[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue,
              width > 0, height > 0 else { return nil }
        return (width, height)
    }

    /// One line on what a screen shows, from what Snag kept when it was captured: for a web page its
    /// address, size, look and place down the page; for a simulator the device; and the image's pixel
    /// size. Nil when nothing is known (a screenshot the owner gave, whose file has gone).
    public static func context(for room: Room) -> String? {
        var parts: [String] = []
        if let web = room.web {
            let place = web.slice.map { "screen \($0) down the page" } ?? "top of the page"
            parts.append("Page: \(oneLine(web.url)), \(web.size.rawValue) (\(web.size.width) x \(web.size.height) viewport), \(web.look.rawValue), \(place).")
        } else if let device = room.simulator {
            parts.append("Device: \(oneLine(device)).")
        }
        if let size = pixelSize(of: room.imagePath) { parts.append("Image: \(size.width) x \(size.height) pixels.") }
        return parts.isEmpty ? nil : parts.joined(separator: " ")
    }
}

/// Ids as an agent is shown them: the first eight characters, or more where two ids on one job start
/// the same, so every id it is shown names one thing.
public enum ShortID {
    /// The fewest characters accepted as an id.
    public static let minimum = 8

    /// The shortest start of `id`, at least `minimum` characters, that no other id in `ids` shares.
    public static func of(_ id: UUID, among ids: [UUID]) -> String {
        let own = id.uuidString.lowercased()
        let others = ids.filter { $0 != id }.map { $0.uuidString.lowercased() }
        var length = minimum
        while length < own.count, others.contains(where: { $0.hasPrefix(own.prefix(length)) }) { length += 1 }
        return String(own.prefix(length))
    }

    /// What an agent typed as an id, tidied: no brackets, quotes or spaces, lower case.
    public static func cleaned(_ text: String) -> String {
        text.trimmingCharacters(in: CharacterSet(charactersIn: " []\"'`,")).lowercased()
    }

    public enum Match<T> {
        case one(T)
        case none
        case many
        /// Under `minimum` characters: too few to be sure which is meant.
        case tooShort
    }

    /// The one item whose id starts with `wanted`, which must be at least `minimum` characters.
    public static func match<T>(_ wanted: String, in items: [T], id: (T) -> UUID) -> Match<T> {
        let text = cleaned(wanted)
        guard text.count >= minimum else { return .tooShort }
        let found = items.filter { id($0).uuidString.lowercased().hasPrefix(text) }
        if found.count == 1 { return .one(found[0]) }
        return found.isEmpty ? .none : .many
    }
}
