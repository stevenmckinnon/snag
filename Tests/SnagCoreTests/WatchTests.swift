import CoreGraphics
import XCTest
@testable import SnagCore

final class ChangeDetectorTests: XCTestCase {
    private let side = Fingerprint.defaultSide

    private func grid(_ value: (_ x: Int, _ y: Int) -> UInt8) -> Fingerprint {
        var cells: [UInt8] = []
        for y in 0..<side { for x in 0..<side { cells.append(value(x, y)) } }
        return Fingerprint(side: side, cells: cells)
    }

    // Three screens that look nothing like each other.
    private var home: Fingerprint { grid { _, y in y < 4 ? 220 : 40 } }
    private var settings: Fingerprint { grid { x, _ in x < 16 ? 200 : 60 } }
    private var detail: Fingerprint { grid { x, y in (x / 8 + y / 8) % 2 == 0 ? 230 : 30 } }

    /// Feeds frames half a second apart, as the Watcher does, and collects what the detector says.
    private func run(_ detector: inout ChangeDetector, _ frames: [Fingerprint], from start: TimeInterval = 0) -> [ChangeDetector.Event] {
        frames.enumerated().compactMap { index, frame in
            detector.feed(frame, at: start + Double(index) * 0.5)
        }
    }

    func testDistanceRunsFromNothingToEverything() {
        let black = grid { _, _ in 0 }, white = grid { _, _ in 255 }
        XCTAssertEqual(black.distance(to: black), 0)
        XCTAssertEqual(black.distance(to: white), 1)
        XCTAssertEqual(home.distance(to: settings), settings.distance(to: home))
        XCTAssertGreaterThan(home.distance(to: settings), ChangeDetector.Settings().changeThreshold)
    }

    func testASteadyScreenIsReportedOnceThenNothing() {
        var detector = ChangeDetector()
        // The first screen counts as new once it has stood still; after that, silence.
        XCTAssertEqual(run(&detector, Array(repeating: home, count: 4)), [.newScreen(index: 0)])
        XCTAssertEqual(run(&detector, Array(repeating: home, count: 40), from: 2), [])
    }

    func testAScreenIsNotReportedBeforeTheQuietPeriodIsUp() {
        var detector = ChangeDetector()
        XCTAssertNil(detector.feed(home, at: 0))
        XCTAssertNil(detector.feed(home, at: 0.5))
        XCTAssertNil(detector.feed(home, at: 1.0))
        XCTAssertEqual(detector.feed(home, at: 1.5), .newScreen(index: 0))
    }

    func testAChangeThatSettlesIsOneNewScreen() {
        var detector = ChangeDetector()
        _ = run(&detector, Array(repeating: home, count: 4))
        let events = run(&detector, Array(repeating: settings, count: 12), from: 2)
        XCTAssertEqual(events, [.newScreen(index: 1)])
        XCTAssertEqual(detector.screens.count, 2)
    }

    func testAnAnimationCountsForNothingUntilItStops() {
        var detector = ChangeDetector()
        _ = run(&detector, Array(repeating: home, count: 4))
        // A bar sweeping across: every frame differs from the one before.
        let sweep = (0..<20).map { step in grid { x, _ in (x + step * 3) % 32 < 6 ? 255 : 30 } }
        XCTAssertEqual(run(&detector, sweep, from: 2), [])
        XCTAssertEqual(run(&detector, Array(repeating: detail, count: 3), from: 12), [])
        XCTAssertEqual(detector.feed(detail, at: 13.5), .newScreen(index: 1))
    }

    func testGoingBackToAnEarlierScreenIsSeenBefore() {
        var detector = ChangeDetector()
        _ = run(&detector, Array(repeating: home, count: 4))
        _ = run(&detector, Array(repeating: settings, count: 4), from: 2)
        _ = run(&detector, Array(repeating: detail, count: 4), from: 4)
        XCTAssertEqual(run(&detector, Array(repeating: home, count: 6), from: 6), [.seenBefore(index: 0)])
        XCTAssertEqual(run(&detector, Array(repeating: settings, count: 6), from: 9), [.seenBefore(index: 1)])
        XCTAssertEqual(detector.screens.count, 3)
    }

    func testATickingClockAndABlinkingCursorAreNotChanges() {
        var detector = ChangeDetector()
        let base = home
        _ = run(&detector, Array(repeating: home, count: 4))
        // A digit changing in the status bar: a few cells shift a little.
        let ticked = grid { x, y in (y == 1 && (14...17).contains(x)) ? 140 : base.cells[y * 32 + x] }
        // A text cursor: one cell, on and off.
        let cursor = grid { x, y in (x == 10 && y == 20) ? 255 : base.cells[y * 32 + x] }
        var frames: [Fingerprint] = []
        for round in 0..<10 { frames += [round % 2 == 0 ? cursor : home, ticked, home] }
        XCTAssertEqual(run(&detector, frames, from: 2), [])
        XCTAssertEqual(detector.screens.count, 1)
    }

    func testASlowFadeIsNotMistakenForStandingStill() {
        var detector = ChangeDetector()
        let base = home
        _ = run(&detector, Array(repeating: home, count: 4))
        // Each step is under the settle threshold, but they add up.
        let fade = (1...60).map { step in grid { x, y in UInt8(min(255, Int(base.cells[y * 32 + x]) + step)) } }
        let events = run(&detector, fade, from: 2)
        XCTAssertEqual(events, [])
    }

    func testThresholdsCanBeTuned() {
        var detector = ChangeDetector(settings: .init(quietPeriod: 0.4))
        XCTAssertNil(detector.feed(home, at: 0))
        XCTAssertEqual(detector.feed(home, at: 0.5), .newScreen(index: 0))

        // With a very high bar for "changed", a different page is the same screen.
        var blunt = ChangeDetector(settings: .init(changeThreshold: 0.9, seenThreshold: 0.9))
        _ = run(&blunt, Array(repeating: home, count: 4))
        XCTAssertEqual(run(&blunt, Array(repeating: settings, count: 6), from: 2), [])
    }

    func testAnInterruptionStartsTheQuietPeriodAgain() {
        var detector = ChangeDetector()
        XCTAssertNil(detector.feed(home, at: 0))
        XCTAssertNil(detector.feed(home, at: 1.0))
        detector.interrupt()
        XCTAssertNil(detector.feed(home, at: 1.5))
        XCTAssertEqual(detector.feed(home, at: 2.7), .newScreen(index: 0))
    }

    func testAnImageShrinksToItsFingerprint() throws {
        // Left half white, right half black, 320 pixels square.
        let size = 320
        let context = try XCTUnwrap(CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0,
                                              space: CGColorSpaceCreateDeviceRGB(),
                                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(CGColor(red: 0, green: 0, blue: 0, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: size, height: size))
        context.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: size / 2, height: size))
        let print = try XCTUnwrap(Fingerprint(image: try XCTUnwrap(context.makeImage())))

        XCTAssertEqual(print.cells.count, 32 * 32)
        XCTAssertGreaterThan(print.cells[5 * 32 + 4], 240)
        XCTAssertLessThan(print.cells[5 * 32 + 28], 15)
        XCTAssertEqual(print.distance(to: print), 0)
    }
}

final class PerchPlacementTests: XCTestCase {
    // A 1440×900 screen with a 25-point menu bar; a second one to its right.
    private let main = PerchPlacement.Screen(frame: CGRect(x: 0, y: 0, width: 1440, height: 900),
                                             visibleFrame: CGRect(x: 0, y: 0, width: 1440, height: 875))
    private let second = PerchPlacement.Screen(frame: CGRect(x: 1440, y: 0, width: 1920, height: 1080),
                                               visibleFrame: CGRect(x: 1440, y: 0, width: 1920, height: 1055))
    private let perch = CGSize(width: 90, height: 52)

    func testHeSitsOnTheTopEdgeNearTheRightCorner() throws {
        let window = CGRect(x: 200, y: 100, width: 400, height: 600)
        let spot = try XCTUnwrap(PerchPlacement.spot(window: window, perch: perch, screens: [main]))
        XCTAssertFalse(spot.tucked)
        XCTAssertEqual(spot.frame.minY, window.maxY)
        XCTAssertEqual(spot.frame.maxX, window.maxX - PerchPlacement.inset)
    }

    func testAFullScreenWindowTucksHimInTheCornerOfThatScreen() throws {
        let spot = try XCTUnwrap(PerchPlacement.spot(window: second.frame, perch: perch, screens: [main, second]))
        XCTAssertTrue(spot.tucked)
        XCTAssertEqual(spot.frame.maxX, second.frame.maxX - PerchPlacement.margin)
        XCTAssertEqual(spot.frame.maxY, second.frame.maxY - PerchPlacement.margin)
    }

    func testAWindowAgainstTheMenuBarTucksHimUnderIt() throws {
        let window = CGRect(x: 0, y: 0, width: 1440, height: 875)
        let spot = try XCTUnwrap(PerchPlacement.spot(window: window, perch: perch, screens: [main]))
        XCTAssertTrue(spot.tucked)
        XCTAssertEqual(spot.frame.maxY, main.visibleFrame.maxY - PerchPlacement.margin)

        // Top edge off the top of the screen altogether, room beside it: beside it, below the menu bar.
        let high = CGRect(x: 100, y: 500, width: 600, height: 600)
        let beside = try XCTUnwrap(PerchPlacement.spot(window: high, perch: perch, screens: [main]))
        XCTAssertTrue(beside.beside)
        XCTAssertFalse(high.intersects(beside.frame))
        XCTAssertTrue(main.visibleFrame.contains(beside.frame))
    }

    func testHeStaysOnTheScreenWhenTheWindowHangsOffTheSide() throws {
        let window = CGRect(x: 1200, y: 100, width: 500, height: 500)
        let spot = try XCTUnwrap(PerchPlacement.spot(window: window, perch: perch, screens: [main]))
        XCTAssertFalse(spot.tucked)
        XCTAssertEqual(spot.frame.maxX, main.visibleFrame.maxX - PerchPlacement.margin)
    }

    func testHeGoesWithTheScreenHoldingMostOfTheWindow() throws {
        let window = CGRect(x: 1300, y: 200, width: 800, height: 500)
        let spot = try XCTUnwrap(PerchPlacement.spot(window: window, perch: perch, screens: [main, second]))
        XCTAssertTrue(second.frame.contains(spot.frame))
    }

    func testNowhereToSitWhenTheWindowIsOffEveryScreen() {
        let window = CGRect(x: 5000, y: 5000, width: 400, height: 400)
        XCTAssertNil(PerchPlacement.spot(window: window, perch: perch, screens: [main, second]))
    }
}

final class WorkshopTests: XCTestCase {
    private func snag(_ title: String) -> Snag {
        Snag(title: title, detail: "d", severity: .minor, box: Box(x: 0, y: 0, w: 0.1, h: 0.1))
    }

    func testARecheckTicksOffOnlyWhatHasGone() {
        let a = snag("a"), b = snag("b"), c = snag("c")
        var room = Room(imagePath: "/x.png", snags: [a, b, c], state: .done)
        let ticked = room.apply(Recheck.Answer(sameScreen: true, stillThere: [2]), asked: [a.id, b.id, c.id])
        XCTAssertEqual(ticked, 2)
        XCTAssertEqual(room.snags.map(\.status), [.fixed, .open, .fixed])
    }

    func testARecheckOfADifferentScreenChangesNothing() {
        let a = snag("a")
        var room = Room(imagePath: "/x.png", snags: [a], state: .done)
        XCTAssertEqual(room.apply(Recheck.Answer(sameScreen: false, stillThere: []), asked: [a.id]), 0)
        XCTAssertEqual(room.snags[0].status, .open)
    }

    func testTheRecheckPromptNumbersTheSnags() {
        let prompt = Recheck.prompt(imagePath: "/s/home.png", screen: "iPhone, Home", snags: [snag("Gap"), snag("Clip")])
        XCTAssertTrue(prompt.contains("/s/home.png"))
        XCTAssertTrue(prompt.contains("1. Gap: d"))
        XCTAssertTrue(prompt.contains("2. Clip: d"))
        // A snag raised before the edge rule ("Heading cut off at top") must be able to clear.
        XCTAssertTrue(prompt.contains("cut by the top or bottom edge of the image"))
        XCTAssertTrue(prompt.contains("Leave its number out"))
    }

    func testTasteFallsBackToTheBuiltInAndSavingItClears() throws {
        let store = TasteStore(file: FileManager.default.temporaryDirectory.appendingPathComponent("snag-\(UUID().uuidString)/taste.md"))
        XCTAssertEqual(store.load(), Rubric.defaultTaste)
        try store.save("- Only this.")
        XCTAssertEqual(store.load(), "- Only this.")
        XCTAssertTrue(store.isCustom)
        try store.save(Rubric.defaultTaste)
        XCTAssertFalse(store.isCustom)
    }

    func testAWalkRoundComesBackWithLostScreenshotsKeptAndHalfDoneWorkMarked() {
        let store = WalkRoundStore(file: FileManager.default.temporaryDirectory.appendingPathComponent("snag-\(UUID().uuidString)/round.json"))
        XCTAssertNil(store.load())
        store.save(WalkRound(rooms: [
            Room(imagePath: "/kept.png", snags: [snag("a")], state: .done),
            Room(imagePath: "/gone.png", state: .done),
            Room(imagePath: "/midway.png", state: .inspecting),
        ]))
        let back = store.load { $0 != "/gone.png" }
        // A screenshot that isn't there just now keeps its screen: it may be on a drive that isn't connected.
        XCTAssertEqual(back?.rooms.map(\.imagePath), ["/kept.png", "/gone.png", "/midway.png"])
        XCTAssertEqual(back?.rooms[2].state, .failed(WalkRoundStore.interrupted))
        store.save(WalkRound())
        XCTAssertNil(store.load())
    }

    func testTheHandOverScriptQuotesAwkwardPaths() throws {
        XCTAssertEqual(Handoff.quoted("/a b/it's"), "'/a b/it'\\''s'")
        let script = Handoff.script(projectFolder: "/Users/x/My App", sheetFile: "/tmp/job sheet.md")
        XCTAssertTrue(script.contains("cd '/Users/x/My App' || exit 1"))
        XCTAssertTrue(script.contains("exec claude \"$(cat '/tmp/job sheet.md')\""))

        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("snag-\(UUID().uuidString)")
        let round = WalkRound(rooms: [Room(imagePath: "/s/home.png", screen: "Home", snags: [snag("Gap")], state: .done)])
        let command = try Handoff.prepare(round: round, projectFolder: "/Users/x/App", in: folder)
        XCTAssertTrue(FileManager.default.isExecutableFile(atPath: command.path))
        let sheet = try String(contentsOf: folder.appendingPathComponent("job-sheet.md"), encoding: .utf8)
        XCTAssertTrue(sheet.contains("**Gap**"))
    }
}
