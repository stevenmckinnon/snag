import XCTest
@testable import SnagCore

final class BattleSnailTests: XCTestCase {
    func testChangesMatchesTheFrames() {
        for mood in SnailMood.allCases {
            XCTAssertTrue(SnailSprite.changes(mood, at: 0))
            for tick in 1...300 {
                let differs = SnailSprite.frame(mood, tick: tick) != SnailSprite.frame(mood, tick: tick - 1)
                XCTAssertEqual(SnailSprite.changes(mood, at: tick), differs, "\(mood) at \(tick)")
            }
        }
    }

    func testIdleHoldsStillMostOfTheTime() {
        let changing = (1...2074).filter { SnailSprite.changes(.idle, at: $0) }.count
        // Blinks and glances only: a handful of changes a cycle, not eight a second.
        XCTAssertLessThan(changing, 2074 / 10)
        XCTAssertTrue(SnailSprite.changes(.idle, at: 33))
        XCTAssertFalse(SnailSprite.changes(.idle, at: 5))
    }

    func testNextChangeFindsTheNextStepOrNone() {
        XCTAssertEqual(SnailSprite.nextChange(.idle, after: 0), 20)
        XCTAssertEqual(SnailSprite.nextChange(.dozing, after: 0), 5)
        // Pleased bounces for a moment, then holds still for good.
        XCTAssertNil(SnailSprite.nextChange(.pleased, after: 12))
        XCTAssertNil(SnailSprite.nextChange(.found, after: 8))
        for mood in SnailMood.allCases {
            for tick in 0..<120 {
                guard let next = SnailSprite.nextChange(mood, after: tick) else { continue }
                XCTAssertGreaterThan(next, tick)
                XCTAssertTrue(SnailSprite.changes(mood, at: next))
                XCTAssertTrue(((tick + 1)..<next).allSatisfy { !SnailSprite.changes(mood, at: $0) }, "\(mood) after \(tick)")
            }
        }
    }
}
