import Foundation

/// The open snags, written for a coding agent to pick up and fix.
public enum JobSheet {
    /// `job` is the app or site these screens are from, named in the heading so the reader can tell
    /// straight away if it has been handed the wrong project's list.
    public static func markdown(for round: WalkRound, job: String? = nil) -> String {
        let rooms = round.rooms.filter { !$0.openSnags.isEmpty }
        guard !rooms.isEmpty else { return "No open snags." }

        var lines = [
            job.map { "# Snag list: \(oneLine($0))" } ?? "# Snag list",
            "",
            "Visual faults found on a walk-round of the app. Fix each one, then re-take the screenshot to check it.",
            "Regions are percentages of the screenshot, from the top-left.",
        ]
        var number = 1
        for room in rooms {
            lines += ["", "## \(oneLine(room.screen ?? room.label))", "", "Screenshot: \(room.imagePath)", ""]
            for snag in room.openSnags {
                let box = snag.box
                let region = "x \(percent(box.x)), y \(percent(box.y)), \(percent(box.w)) wide, \(percent(box.h)) tall"
                lines.append("\(number). **\(oneLine(snag.title))** (\(snag.severity.rawValue)). \(oneLine(snag.detail)) Region: \(region).")
                number += 1
            }
        }
        return lines.joined(separator: "\n")
    }

    /// The model's words on one line, so a stray line break can't split a numbered item or start a heading.
    static func oneLine(_ text: String) -> String {
        text.components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }.joined(separator: " ")
    }

    static func percent(_ fraction: Double) -> String {
        "\(Int((fraction * 100).rounded()))%"
    }
}
