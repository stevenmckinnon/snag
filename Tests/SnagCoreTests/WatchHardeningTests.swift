import CoreGraphics
import XCTest
@testable import SnagCore

/// Faults found exercising "Watch a window" for real: animated content, windows going out of sight,
/// where the perch sits, and which windows can be picked.
final class AnimatedScreenTests: XCTestCase {
    private let side = Fingerprint.defaultSide
    private var seed: UInt32 = 1

    private func grid(_ value: (_ x: Int, _ y: Int) -> UInt8) -> Fingerprint {
        var cells: [UInt8] = []
        for y in 0..<side { for x in 0..<side { cells.append(value(x, y)) } }
        return Fingerprint(side: side, cells: cells)
    }

    /// Repeatable noise, so the tests don't depend on luck.
    private func noise() -> UInt8 {
        seed = seed &* 1_664_525 &+ 1_013_904_223
        return UInt8(truncatingIfNeeded: seed >> 24)
    }

    private var home: Fingerprint { grid { _, y in y < 4 ? 220 : 40 } }
    private var detail: Fingerprint { grid { x, y in (x / 8 + y / 8) % 2 == 0 ? 230 : 30 } }

    /// A screen with a video playing in a block of `width` by `height` cells: a new frame every time.
    private func player(width: Int = 10, height: Int = 8) -> Fingerprint {
        grid { x, y in
            (4..<(4 + width)).contains(x) && (12..<(12 + height)).contains(y) ? noise() : (x < 16 ? 200 : 60)
        }
    }

    /// Feeds frames half a second apart, as the Watcher does, and collects what the detector says.
    private func run(_ detector: inout ChangeDetector, _ frames: [Fingerprint], from start: TimeInterval) -> [ChangeDetector.Event] {
        frames.enumerated().compactMap { index, frame in detector.feed(frame, at: start + Double(index) * 0.5) }
    }

    private func settled(on frame: Fingerprint) -> ChangeDetector {
        var detector = ChangeDetector()
        _ = run(&detector, Array(repeating: frame, count: 4), from: 0)
        return detector
    }

    // Before: a video on the screen meant every frame differed from the last, so the screen never
    // counted as settled and was never inspected, with no sign anything was wrong.
    func testAPlayingVideoStillLetsTheRestOfTheScreenSettle() {
        var detector = settled(on: home)
        let video = (0..<30).map { _ in player() }
        XCTAssertEqual(run(&detector, video, from: 2), [.newScreen(index: 1)])
        XCTAssertEqual(detector.screens.count, 2)
    }

    func testGoingBackToTheScreenWithTheVideoIsSeenBefore() {
        var detector = settled(on: home)
        // Long enough for the video to count as restless (ten seconds and more).
        _ = run(&detector, (0..<30).map { _ in player() }, from: 2)
        XCTAssertEqual(run(&detector, Array(repeating: detail, count: 8), from: 17), [.newScreen(index: 2)])
        XCTAssertEqual(run(&detector, (0..<20).map { _ in player() }, from: 21), [.seenBefore(index: 1)])
        XCTAssertEqual(detector.screens.count, 3)
    }

    func testAVideoFillingMostOfTheWindowNeverCountsAsSettled() {
        var detector = settled(on: home)
        // 28 × 24 cells: two thirds of the window. Nothing still enough to inspect.
        XCTAssertEqual(run(&detector, (0..<30).map { _ in player(width: 28, height: 20) }, from: 2), [])
        XCTAssertEqual(detector.screens.count, 1)
    }

    func testAPageTransitionIsNotMistakenForAnimation() {
        var detector = settled(on: home)
        let between = grid { x, y in (x + y) % 2 == 0 ? 128 : 90 }
        let events = run(&detector, [between, between] + Array(repeating: detail, count: 4), from: 2)
        XCTAssertEqual(events, [.newScreen(index: 1)])
        XCTAssertFalse(detector.restless.contains(true))
    }

    func testAfterLongScrollingTheScreenSettlesAsSoonAsItStops() {
        var detector = settled(on: home)
        // Six seconds of the whole page moving: every cell restless, too many to leave out.
        let scrolling = (0..<12).map { step in grid { x, y in ((x + y + step * 5) / 4) % 2 == 0 ? 230 : 30 } }
        XCTAssertEqual(run(&detector, scrolling, from: 2), [])
        // It stops. The usual quiet period, not a wait for every cell to calm down.
        XCTAssertNil(detector.feed(detail, at: 8.0))
        XCTAssertNil(detector.feed(detail, at: 8.5))
        XCTAssertNil(detector.feed(detail, at: 9.0))
        XCTAssertEqual(detector.feed(detail, at: 9.5), .newScreen(index: 1))
    }

    func testAnInterruptionForgetsWhatWasRestless() {
        var detector = settled(on: home)
        _ = run(&detector, (0..<30).map { _ in player() }, from: 2)
        XCTAssertTrue(detector.restless.contains(true))
        detector.interrupt()
        XCTAssertFalse(detector.restless.contains(true))
    }

    func testDistanceCanLeaveCellsOut() {
        let a = grid { x, _ in x == 0 ? 255 : 0 }
        let b = grid { _, _ in 0 }
        let firstColumn = (0..<(side * side)).map { $0 % side == 0 }
        XCTAssertGreaterThan(a.distance(to: b), 0)
        XCTAssertEqual(a.distance(to: b, ignoring: firstColumn), 0)
        XCTAssertEqual(a.distance(to: b, ignoring: Array(repeating: true, count: side * side)), 1)
        // A mask of the wrong size is ignored rather than trusted.
        XCTAssertEqual(a.distance(to: b, ignoring: [true]), a.distance(to: b))
    }
}

final class WindowPresenceTests: XCTestCase {
    // Before: a window that was minimised, hidden or on another Space dropped out of the listing the
    // Watcher used, and watching stopped with "The window was closed." Now it's a pause.
    func testOutOfSightIsAPauseThatSaysSoOnlyAfterAMoment() {
        var presence = WindowPresence()
        XCTAssertEqual(presence.note(.onScreen, at: 0), .onScreen)
        XCTAssertEqual(presence.note(.hidden, at: 1), .hidden(away: false))
        XCTAssertEqual(presence.note(.hidden, at: 1.5), .hidden(away: false))
        XCTAssertEqual(presence.note(.hidden, at: 2.0), .hidden(away: true))
        XCTAssertEqual(presence.note(.onScreen, at: 5), .onScreen)
        // Back on screen starts the clock again.
        XCTAssertEqual(presence.note(.hidden, at: 6), .hidden(away: false))
    }

    func testABlinkOutOfTheListingIsNotAClose() {
        var presence = WindowPresence()
        XCTAssertEqual(presence.note(.missing, at: 0), .checking)
        XCTAssertEqual(presence.note(.missing, at: 0.3), .checking)
        XCTAssertEqual(presence.note(.onScreen, at: 0.35), .onScreen)
        XCTAssertEqual(presence.note(.missing, at: 1), .checking)
        XCTAssertEqual(presence.note(.missing, at: 1.5), .gone)
    }

    func testTheReasonSaysWhetherTheAppQuitOrTheWindowClosed() {
        XCTAssertEqual(WindowRules.goneReason(app: "Simulator", appStillRunning: false), "Simulator quit.")
        XCTAssertEqual(WindowRules.goneReason(app: "Simulator", appStillRunning: true), "The window was closed.")
        XCTAssertTrue(WindowRules.awayReason.contains("minimised"))
    }
}

final class WindowRulesTests: XCTestCase {
    private let me: Int32 = 100
    private let names: Set<String> = ["Snag"]

    private func pickable(_ app: String, pid: Int32 = 200, layer: Int = 0, alpha: Double = 1,
                          size: CGSize = CGSize(width: 400, height: 800)) -> Bool {
        WindowRules.isPickable(app: app, pid: pid, layer: layer, alpha: alpha, size: size, ownPID: me, ownNames: names)
    }

    func testOrdinaryWindowsOfOtherAppsCanBePicked() {
        XCTAssertTrue(pickable("Simulator"))
        XCTAssertTrue(pickable("Safari"))
    }

    // Before: only this process's windows were left out, so a second copy of Snag (the installed app
    // while a dev build runs) was offered in the picker.
    func testSnagsOwnWindowsAndPerchAreNeverOffered() {
        XCTAssertFalse(pickable("Simulator", pid: me))
        XCTAssertFalse(pickable("Snag", pid: 300))
        // The perch is a floating panel: layer 3.
        XCTAssertFalse(pickable("Snag", pid: me, layer: 3, size: CGSize(width: 92, height: 52)))
        XCTAssertFalse(pickable("Other", layer: 3))
    }

    func testFurnitureTinyAndInvisibleWindowsAreLeftOut() {
        XCTAssertFalse(pickable("Dock"))
        XCTAssertFalse(pickable("Safari", size: CGSize(width: 120, height: 800)))
        XCTAssertFalse(pickable("Safari", alpha: 0))
    }

    // Before: two sessions started in the same second shared a folder, and the second one's
    // "App – 1.png" overwrote the first one's, which a room still pointed at.
    func testASessionNeverReusesAnotherSessionsFolder() {
        let root = URL(fileURLWithPath: "/captures", isDirectory: true)
        let taken: Set<String> = ["/captures/2026-12-05T10-00-00Z", "/captures/2026-12-05T10-00-00Z 2"]
        let folder = WindowRules.sessionFolder(in: root, stamp: "2026-12-05T10-00-00Z") { taken.contains($0.path) }
        XCTAssertEqual(folder.path, "/captures/2026-12-05T10-00-00Z 3")
        XCTAssertEqual(WindowRules.sessionFolder(in: root, stamp: "fresh") { _ in false }.lastPathComponent, "fresh")
    }
}

final class PerchHardeningTests: XCTestCase {
    // A 1512×982 laptop screen with a 33-point menu bar and a 49-point Dock, like the one this was tried on.
    private let laptop = PerchPlacement.Screen(frame: CGRect(x: 0, y: 0, width: 1512, height: 982),
                                               visibleFrame: CGRect(x: 0, y: 49, width: 1512, height: 900))
    private let perch = CGSize(width: 92, height: 52)

    // Before: with no room above, he went to the top-right corner of the *screen*, wherever the window
    // was, so he sat over some other window (seen live: over another app's "Start over" button).
    func testWithNoRoomAboveHeTucksIntoTheWindowsOwnCorner() throws {
        let window = CGRect(x: 0, y: 449, width: 1512, height: 500)   // against the menu bar, full width
        let spot = try XCTUnwrap(PerchPlacement.spot(window: window, perch: perch, screens: [laptop]))
        XCTAssertTrue(spot.tucked)
        XCTAssertTrue(window.contains(spot.frame))
        XCTAssertEqual(spot.frame.maxX, window.maxX - PerchPlacement.margin)
        XCTAssertEqual(spot.frame.maxY, window.maxY - PerchPlacement.margin)
    }

    // Seen live: tucked inside the corner, he sat over the watched window's own "Next" button. With room
    // beside the window he sits there instead, level with its top, touching nothing of the window's.
    func testWithNoRoomAboveButRoomBesideHeSitsBesideTheTopCorner() throws {
        let window = CGRect(x: 500, y: 497, width: 520, height: 452)   // against the menu bar, mid-screen
        let spot = try XCTUnwrap(PerchPlacement.spot(window: window, perch: perch, screens: [laptop]))
        XCTAssertFalse(spot.tucked)
        XCTAssertTrue(spot.beside)
        XCTAssertFalse(window.intersects(spot.frame))
        XCTAssertEqual(spot.frame.minX, window.maxX + PerchPlacement.margin)
        XCTAssertEqual(spot.frame.maxY, window.maxY)

        // No room on the right: the left.
        let rightHand = CGRect(x: 900, y: 497, width: 612, height: 452)
        let left = try XCTUnwrap(PerchPlacement.spot(window: rightHand, perch: perch, screens: [laptop]))
        XCTAssertTrue(left.beside)
        XCTAssertEqual(left.frame.maxX, rightHand.minX - PerchPlacement.margin)
    }

    func testTuckedHeStaysOnScreenWhenTheWindowHangsOffTheSide() throws {
        let window = CGRect(x: 1300, y: 449, width: 700, height: 500)
        // No room on its right (off the screen), so beside its left edge; on screen either way.
        let spot = try XCTUnwrap(PerchPlacement.spot(window: window, perch: perch, screens: [laptop]))
        XCTAssertTrue(laptop.visibleFrame.contains(spot.frame))
        XCTAssertTrue(spot.beside)
        XCTAssertEqual(spot.frame.maxX, window.minX - PerchPlacement.margin)
        // Filling the screen's width too: tucked inside its own corner, on screen.
        let wide = CGRect(x: -100, y: 449, width: 1700, height: 500)
        let tucked = try XCTUnwrap(PerchPlacement.spot(window: wide, perch: perch, screens: [laptop]))
        XCTAssertTrue(tucked.tucked)
        XCTAssertTrue(laptop.visibleFrame.contains(tucked.frame))
        XCTAssertTrue(wide.contains(tucked.frame))
    }

    func testTheRoomAboveCanBeOnADisplayArrangedAboveThisOne() throws {
        let above = PerchPlacement.Screen(frame: CGRect(x: 0, y: 982, width: 1920, height: 1080),
                                          visibleFrame: CGRect(x: 0, y: 982, width: 1920, height: 1055))
        // Mostly on the laptop, its top dragged up across the menu bar onto the display above.
        let window = CGRect(x: 200, y: 300, width: 600, height: 720)
        let spot = try XCTUnwrap(PerchPlacement.spot(window: window, perch: perch, screens: [laptop, above]))
        XCTAssertFalse(spot.tucked)
        XCTAssertEqual(spot.frame.minY, window.maxY)
        XCTAssertTrue(above.visibleFrame.contains(spot.frame))
    }

    func testADisplayToTheLeftWithNegativeCoordinates() throws {
        let left = PerchPlacement.Screen(frame: CGRect(x: -1920, y: -98, width: 1920, height: 1080),
                                         visibleFrame: CGRect(x: -1920, y: -98, width: 1920, height: 1055))
        let window = CGRect(x: -1500, y: 100, width: 800, height: 600)
        let spot = try XCTUnwrap(PerchPlacement.spot(window: window, perch: perch, screens: [laptop, left]))
        XCTAssertFalse(spot.tucked)
        XCTAssertEqual(spot.frame.maxX, window.maxX - PerchPlacement.inset)
        XCTAssertTrue(left.visibleFrame.contains(spot.frame))
    }

    // Before: the perch floats, so when another app's window came in front of the watched one he was
    // left hovering over that other window.
    func testAWindowInFrontOverHisSpotCoversHim() {
        let spot = CGRect(x: 690, y: 682, width: 92, height: 52)
        XCTAssertTrue(PerchPlacement.isCovered(spot, by: [CGRect(x: 0, y: 49, width: 1512, height: 900)]))
        XCTAssertFalse(PerchPlacement.isCovered(spot, by: [CGRect(x: 0, y: 49, width: 600, height: 900)]))
        // Edges touching isn't covering.
        XCTAssertFalse(PerchPlacement.isCovered(spot, by: [CGRect(x: 782, y: 600, width: 300, height: 300)]))
        XCTAssertFalse(PerchPlacement.isCovered(spot, by: []))
    }
}

final class ScreenNameTests: XCTestCase {
    // Seen live: a second watch of the same app after a relaunch added another "SnagFixture – 1".
    func testASecondWatchOfTheSameAppDoesNotRepeatANameOnTheWalkRound() {
        XCTAssertEqual(WindowRules.screenName(app: "Simulator", number: 1, taken: []), "Simulator – 1")
        XCTAssertEqual(WindowRules.screenName(app: "Simulator", number: 1, taken: ["Simulator – 1", "Simulator – 2"]), "Simulator – 3")
        XCTAssertEqual(WindowRules.screenName(app: "Simulator", number: 2, taken: ["Simulator – 1"]), "Simulator – 2")
        XCTAssertEqual(WindowRules.screenName(app: "Web: a/b", number: 1, taken: ["Other – 1"]), "Web- a-b – 1")
    }
}
