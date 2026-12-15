import XCTest
@testable import SnagCore

/// Faults a review of the hardening work found: a cancelled call that still ran, a loading screen
/// inspected as well as the screen it turned into, a screen never saved after a gap in watching, and
/// smaller ones in the sitemap walk and the saved walk-round.
final class CancelledCallTests: XCTestCase {
    private var scratch: URL!

    override func setUpWithError() throws {
        scratch = FileManager.default.temporaryDirectory.appendingPathComponent("snag-cli-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: scratch)
    }

    /// Stands in for Claude Code: writes its process id to the file named by its first argument, then
    /// waits half a minute (a call in progress).
    private func stub() throws -> URL {
        let file = scratch.appendingPathComponent("slow-claude")
        try """
        #!/bin/sh
        echo $$ > "$1"
        exec /bin/sleep 30
        """.write(to: file, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: file.path)
        return file
    }

    // Before: the "cancelled?" check ran on a dispatch queue, where it's always false, so a call
    // cancelled before its process started still started it and ran to the end, on the owner's bill.
    func testACallCancelledBeforeItStartsNeverStartsTheProcess() async throws {
        let stub = try stub(), marker = scratch.appendingPathComponent("started")
        let scratch = self.scratch!
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await ClaudeCLI.launch(executable: stub, arguments: [marker.path], input: Data("prompt".utf8), workingDirectory: scratch)
        }
        do {
            _ = try await task.value
            XCTFail("a cancelled call returned a reply")
        } catch is CancellationError {}
        try await Task.sleep(nanoseconds: 500_000_000)
        XCTAssertFalse(FileManager.default.fileExists(atPath: marker.path), "the process was started")
    }

    func testTheClaudeCallItselfGivesUpAtOnceWhenAlreadyCancelled() async {
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await ClaudeCLI.run(prompt: "p", schema: "{}", tools: ["Read"], workingDirectory: FileManager.default.temporaryDirectory)
        }
        do {
            _ = try await task.value
            XCTFail("a cancelled call returned a reply")
        } catch {
            XCTAssertTrue(error is CancellationError, "\(error)")
        }
    }

    func testACallCancelledWhileRunningStopsTheProcess() async throws {
        let stub = try stub(), marker = scratch.appendingPathComponent("started")
        let scratch = self.scratch!
        let task = Task {
            try await ClaudeCLI.launch(executable: stub, arguments: [marker.path], input: Data("prompt".utf8), workingDirectory: scratch)
        }
        var pid: pid_t?
        for _ in 0..<100 where pid == nil {
            try await Task.sleep(nanoseconds: 50_000_000)
            pid = (try? String(contentsOf: marker, encoding: .utf8)).flatMap { Int32($0.trimmingCharacters(in: .whitespacesAndNewlines)) }
        }
        let running = try XCTUnwrap(pid, "the process never started")
        XCTAssertEqual(kill(running, 0), 0, "it should be running")

        let cancelled = Date()
        task.cancel()
        do {
            _ = try await task.value
            XCTFail("a cancelled call returned a reply")
        } catch is CancellationError {}
        XCTAssertLessThan(Date().timeIntervalSince(cancelled), 5, "it ran on instead of stopping")
        XCTAssertEqual(kill(running, 0), -1, "the process is still there")
        XCTAssertEqual(errno, ESRCH)
    }

    func testAnUncancelledCallGetsWhatTheProcessWrote() async throws {
        let ran = try await ClaudeCLI.launch(executable: URL(fileURLWithPath: "/bin/cat"), arguments: [],
                                             input: Data("the prompt".utf8), workingDirectory: scratch)
        XCTAssertEqual(String(decoding: ran.output, as: UTF8.self), "the prompt")
        XCTAssertEqual(ran.status, 0)
    }
}

final class LoadingScreenTests: XCTestCase {
    private let side = Fingerprint.defaultSide

    private func grid(_ value: (_ x: Int, _ y: Int) -> UInt8) -> Fingerprint {
        var cells: [UInt8] = []
        for y in 0..<side { for x in 0..<side { cells.append(value(x, y)) } }
        return Fingerprint(side: side, cells: cells)
    }

    private var home: Fingerprint { grid { _, y in y < 4 ? 220 : 40 } }
    private var content: Fingerprint { grid { x, y in (x / 8 + y / 8) % 2 == 0 ? 230 : 30 } }

    /// A blank page with a spinner in the middle (6 × 6 cells, under 4% of the window), one step on per frame.
    private func spinner(_ step: Int) -> Fingerprint {
        grid { x, y in (13..<19).contains(x) && (13..<19).contains(y) ? UInt8(20 + ((x + y + step) % 4) * 60) : 245 }
    }

    /// Grey skeleton bars across a third of the window, pulsing lighter and darker every frame.
    private func shimmer(_ step: Int) -> Fingerprint {
        grid { _, y in (8..<18).contains(y) ? (step % 2 == 0 ? 120 : 175) : 245 }
    }

    private func run(_ detector: inout ChangeDetector, _ frames: [Fingerprint], from start: TimeInterval) -> [ChangeDetector.Event] {
        frames.enumerated().compactMap { index, frame in detector.feed(frame, at: start + Double(index) * 0.5) }
    }

    private func settled(on frame: Fingerprint) -> ChangeDetector {
        var detector = ChangeDetector()
        _ = run(&detector, Array(repeating: frame, count: 4), from: 0)
        return detector
    }

    // Before: the spinner counted as animation after two seconds and was left out, the rest of the
    // loading screen settled, and it was inspected; then the content arrived and was inspected too.
    func testASpinnerThatGivesWayToContentWithinTenSecondsIsOneNewScreen() {
        var detector = settled(on: home)
        // Ten seconds of spinner, polled every half second as the Watcher does, then the content.
        let loading = (0..<20).map(spinner)
        let events = run(&detector, loading + Array(repeating: content, count: 8), from: 2)
        XCTAssertEqual(events, [.newScreen(index: 1)])
        XCTAssertEqual(detector.screens.count, 2)
        XCTAssertEqual(detector.screens[1].distance(to: content), 0, "the screen kept is the content, not the loading state")
    }

    func testAPulsingSkeletonThatGivesWayToContentIsOneNewScreen() {
        var detector = settled(on: home)
        let events = run(&detector, (0..<16).map(shimmer) + Array(repeating: content, count: 8), from: 2)
        XCTAssertEqual(events, [.newScreen(index: 1)])
        XCTAssertEqual(detector.screens[1].distance(to: content), 0)
    }

    func testASpinnerThatNeverStopsStillLetsTheScreenSettleInTheEnd() {
        // A looping animation is still left out, once it has run for longer than any load.
        var detector = settled(on: home)
        XCTAssertEqual(run(&detector, (0..<30).map(spinner), from: 2), [.newScreen(index: 1)])
    }

    // Before: the detector kept "the screen we're on" through a gap in watching, so coming back to a
    // screen whose full-size save had failed said nothing, and it was never saved.
    func testAfterAGapTheSameScreenIsSeenBeforeSoAnUnsavedOneCanBeSaved() {
        var detector = settled(on: home)
        XCTAssertEqual(detector.current, 0)
        detector.interrupt()
        XCTAssertNil(detector.current)
        XCTAssertEqual(run(&detector, Array(repeating: home, count: 4), from: 5), [.seenBefore(index: 0)])
        XCTAssertEqual(detector.screens.count, 1)
    }
}

final class ReviewSmallFixTests: XCTestCase {
    private let site = URL(string: "https://example.com")!

    private func urlset(_ locations: [String]) -> Data {
        Data(("<urlset>" + locations.map { "<url><loc>\($0)</loc></url>" }.joined() + "</urlset>").utf8)
    }

    func testOnlyTheFirstFiveSitemapsInRobotsAreRead() async {
        let named = (1...8).map { "https://example.com/s\($0).xml" }
        let robots = Data(named.map { "Sitemap: \($0)" }.joined(separator: "\n").utf8)
        var asked: [String] = []
        let walk = await Sitemap.walk(site) { url in
            asked.append(url.absoluteString)
            if url.path == "/robots.txt" { return robots }
            return self.urlset(["https://example.com\(url.path).page"])
        }
        XCTAssertEqual(asked, ["https://example.com/robots.txt"] + named.prefix(5) + ["https://example.com/sitemap.xml"])
        XCTAssertEqual(walk.unreadSitemaps, 3)
        XCTAssertFalse(walk.outOfTime)
    }

    func testAWalkThatRunsOutOfTimeUsesWhatItHasAndSaysSo() async {
        var now: TimeInterval = 0
        let index = Data(("<sitemapindex>" + (1...4).map { "<sitemap><loc>https://example.com/part\($0).xml</loc></sitemap>" }.joined() + "</sitemapindex>").utf8)
        var asked: [String] = []
        // Every file takes 25 seconds to come.
        let walk = await Sitemap.walk(site, deadline: 60, clock: { now }) { url in
            asked.append(url.path)
            now += 25
            switch url.path {
            case "/sitemap.xml": return index
            case "/part1.xml": return self.urlset(["https://example.com/a", "https://example.com/b"])
            default: return nil
            }
        }
        XCTAssertEqual(asked, ["/robots.txt", "/sitemap.xml", "/part1.xml"], "nothing more is fetched after a minute")
        XCTAssertTrue(walk.outOfTime)
        XCTAssertEqual(walk.pages.map(\.path), ["/a", "/b"])
        let notes = Sitemap.notes(for: walk, site: site, limit: Sitemap.defaultLimit)
        XCTAssertEqual(notes.first, "Reading example.com's sitemaps took over 60 seconds, so Snag stopped there and used the pages it had found.")
    }

    func testAWebCaptureOverTheLimitSaysHowToAddTheRest() {
        let files = (1...7).map { URL(fileURLWithPath: "/captures/shot \($0).png") }
        let plan = WalkRound().plan(adding: ImageFiles.Intake(images: files), limit: 3, keys: { [$0] })
        XCTAssertEqual(plan.paths.count, 3)
        XCTAssertEqual(plan.message(next: "The rest are saved beside them."),
                       "Added the first 3 of 7 screenshots: he takes 3 in one go (change it in Settings). The rest are saved beside them.")
        XCTAssertEqual(plan.message, plan.message(next: nil))
    }

    func testPlainHttpIsFlaggedExceptOnThisMac() {
        XCTAssertTrue(WebShot.isUnencrypted(URL(string: "http://example.com/login")))
        XCTAssertFalse(WebShot.isUnencrypted(URL(string: "https://example.com/login")))
        XCTAssertFalse(WebShot.isUnencrypted(URL(string: "http://localhost:3000/login")))
        XCTAssertFalse(WebShot.isUnencrypted(URL(string: "http://127.0.0.1:8080/")))
        XCTAssertFalse(WebShot.isUnencrypted(nil))
    }

    // Screens whose screenshots have gone are kept now (the file may be on a drive that isn't
    // connected), so saving what was restored keeps them, and they're listed again until they're back.
    func testSavingARestoredWalkRoundKeepsTheScreenshotsThatWentMissing() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("snag-store-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = WalkRoundStore(file: folder.appendingPathComponent("walk-round.json"))
        store.save(WalkRound(rooms: [Room(imagePath: "/s/kept.png"), Room(imagePath: "/s/gone.png")]))
        let first = store.restore { $0 == "/s/kept.png" }
        XCTAssertEqual(first.missing, ["/s/gone.png"])
        store.save(first.round ?? WalkRound())
        XCTAssertEqual(store.restore { $0 == "/s/kept.png" }.missing, ["/s/gone.png"])
        XCTAssertEqual(store.restore { _ in true }.missing, [], "back again: nothing missing")
    }
}

final class SignInTests: XCTestCase {
    func testTheStatusAnswerSaysSignedInOrOut() {
        XCTAssertEqual(ClaudeCLI.signIn(from: Data(#"{"loggedIn": true, "authMethod": "claude.ai"}"#.utf8)), .signedIn)
        XCTAssertEqual(ClaudeCLI.signIn(from: Data(#"{"loggedIn": false}"#.utf8)), .signedOut)
    }

    func testAnAnswerHeCannotReadIsUnknownNotSignedOut() {
        XCTAssertEqual(ClaudeCLI.signIn(from: Data("error: unknown command 'auth'".utf8)), .unknown)
        XCTAssertEqual(ClaudeCLI.signIn(from: Data(#"{"authMethod": "none"}"#.utf8)), .unknown)
        XCTAssertEqual(ClaudeCLI.signIn(from: Data()), .unknown)
    }

    func testAskingARealProgramReadsWhatItPrints() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("snag-signin-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let stub = folder.appendingPathComponent("claude")
        try "#!/bin/sh\necho '{\"loggedIn\": false}'\n".write(to: stub, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: stub.path)
        let status = await ClaudeCLI.signInStatus(executable: stub.path)
        XCTAssertEqual(status, .signedOut)
        let none = await ClaudeCLI.signInStatus(executable: nil)
        XCTAssertEqual(none, .unknown)
    }
}
