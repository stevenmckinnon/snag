import XCTest
@testable import SnagCore

final class SnailSpriteTests: XCTestCase {
    func testEveryFrameIsTheSameSizeAndOnlyUsesKnownColours() {
        for mood in SnailMood.allCases {
            for tick in 0..<200 {
                let frame = SnailSprite.frame(mood, tick: tick)
                XCTAssertEqual(frame.count, SnailSprite.rows, "\(mood) \(tick)")
                for line in frame {
                    XCTAssertEqual(line.count, SnailSprite.columns, "\(mood) \(tick)")
                    XCTAssertTrue(line.allSatisfy { SnailSprite.characters.contains($0) }, "\(mood) \(tick): \(line)")
                }
            }
        }
    }

    func testIdleStartsAsTheDrawingAndBlinks() {
        XCTAssertEqual(SnailSprite.frame(.idle, tick: 0), SnailSprite.base)
        XCTAssertNotEqual(SnailSprite.frame(.idle, tick: 33), SnailSprite.base)
        XCTAssertFalse(SnailSprite.frame(.idle, tick: 33).joined().contains("K"), "eyes shut")
    }

    func testEveryMoodMoves() {
        for mood in SnailMood.allCases {
            let frames = Set((0..<200).map { SnailSprite.frame(mood, tick: $0) })
            XCTAssertGreaterThan(frames.count, 1, "\(mood) never changes")
        }
    }

    func testHeKeepsHisShellAndHatWhateverHeDoes() {
        func count(_ characters: String, in frame: [String]) -> Int { frame.joined().filter { characters.contains($0) }.count }
        let shell = count("Ss", in: SnailSprite.base), hat = count("Ww", in: SnailSprite.base)
        for mood in SnailMood.allCases {
            for tick in 0..<200 {
                let frame = SnailSprite.frame(mood, tick: tick)
                XCTAssertEqual(count("Ss", in: frame), shell, "\(mood) \(tick)")
                XCTAssertEqual(count("Ww", in: frame), hat, "\(mood) \(tick)")
            }
        }
    }

    /// The site draws him from its own copy of these frames (site/src/snail.ts). To check the two
    /// agree, run with SNAIL_DUMP set to a file, then `node site/scripts/check-snail.mjs <file>`.
    func testDumpsFramesWhenAsked() throws {
        guard let path = ProcessInfo.processInfo.environment["SNAIL_DUMP"] else { return }
        var frames: [String: [[String]]] = [:]
        for mood in SnailMood.allCases { frames[mood.rawValue] = (0..<200).map { SnailSprite.frame(mood, tick: $0) } }
        try JSONEncoder().encode(frames).write(to: URL(fileURLWithPath: path))
    }

    func testMarksShowWhatHeFound() {
        XCTAssertTrue(SnailSprite.frame(.pleased, tick: SnailSprite.stillTick).joined().contains("G"))
        XCTAssertGreaterThan(SnailSprite.frame(.found, tick: SnailSprite.stillTick).joined().filter { $0 == "R" }.count, 1)
        XCTAssertFalse(SnailSprite.frame(.hiding, tick: 4).joined().contains("K"), "head in")
    }
}
