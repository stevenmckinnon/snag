import Foundation

/// A snag the owner writes in themselves, because he missed it. It goes on the list like any other:
/// open, counted, in the copied list and in what an agent is given, marked as the owner's. An agent
/// may report it fixed or query it; only the owner rules. It is never sent back to him: not in an
/// inspection's prompt, not in a look again, never on the "not a snag" list. A fresh inspection of
/// its screen keeps it.
public enum OwnerSnag {
    /// The longest title and detail kept.
    public static let titleLimit = 120
    public static let detailLimit = 600

    /// How it is marked for a client or an agent (the report, get_snags, the copied list).
    public static let mark = "Raised by the owner"
    /// How the app marks it to the owner.
    public static let markInApp = "Added by you"

    /// A snag from what the owner typed. `point` is where they pointed, as fractions of the screenshot
    /// from its top-left; without one it is about the whole screen. Nil when there is no title.
    public static func make(title: String, detail: String = "", severity: Severity,
                            at point: (x: Double, y: Double)? = nil, id: UUID = UUID()) -> Snag? {
        let title = cut(JobSheet.oneLine(title), to: titleLimit)
        guard !title.isEmpty else { return nil }
        let detail = cut(detail.trimmingCharacters(in: .whitespacesAndNewlines), to: detailLimit)
        let box = point.map { Box.around(x: $0.x, y: $0.y) } ?? .whole
        return Snag(id: id, title: title, detail: detail, severity: severity, box: box, raisedByOwner: true)
    }

    static func cut(_ text: String, to limit: Int) -> String {
        text.count > limit ? String(text.prefix(limit)).trimmingCharacters(in: .whitespaces) : text
    }
}

public extension Room {
    /// Fold a fresh inspection's reply in, keeping the snags the owner wrote in after his.
    mutating func takeKeepingOwnerSnags(_ reply: ClaudeCLI.Reply) {
        let kept = ownerSnags
        take(reply)
        snags += kept
    }

    /// Ready for a fresh inspection: his snags go, the owner's stay.
    mutating func clearForFreshInspection() {
        snags = ownerSnags
    }
}

public extension WalkRound {
    /// Put a snag the owner wrote in on this screen. A new open snag means the job isn't finished, so
    /// any sign-off goes. False when the screen isn't on this walk-round or the snag isn't the owner's.
    @discardableResult
    mutating func raise(_ snag: Snag, on roomID: Room.ID) -> Bool {
        guard snag.raisedByOwner, let index = rooms.firstIndex(where: { $0.id == roomID }),
              !rooms[index].snags.contains(where: { $0.id == snag.id }) else { return false }
        rooms[index].snags.append(snag)
        if snag.status == .open { signOff = nil }
        return true
    }

    /// Take a snag the owner wrote in off its screen again (undoing it). Returns it, or nil if it
    /// isn't here or isn't the owner's.
    @discardableResult
    mutating func withdraw(_ snagID: Snag.ID) -> Snag? {
        for r in rooms.indices {
            if let s = rooms[r].snags.firstIndex(where: { $0.id == snagID && $0.raisedByOwner }) {
                return rooms[r].snags.remove(at: s)
            }
        }
        return nil
    }
}
