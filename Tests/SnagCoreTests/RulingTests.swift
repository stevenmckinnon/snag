import XCTest
@testable import SnagCore

final class RulingTests: XCTestCase {
    private var folder: URL!
    private var store: RulingStore!

    override func setUp() {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("snag-rulings-\(UUID().uuidString)")
        try! FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        store = RulingStore(folder: folder.appendingPathComponent("rulings"))
    }

    override func tearDown() { try? FileManager.default.removeItem(at: folder) }

    private func room(_ name: String = "Bin Man – 1") -> Room {
        let file = folder.appendingPathComponent("\(name).png")
        try! Data([1, 2, 3]).write(to: file)
        return Room(imagePath: file.path, screen: "macOS, home", state: .done)
    }

    private func snag(_ title: String) -> Snag {
        Snag(title: title, detail: "Detail.", severity: .minor, box: Box(x: 0, y: 0, w: 1, h: 1))
    }

    func testRulingsAreKeptWithACopyOfTheScreenshot() throws {
        let home = room()
        let real = snag("Button off centre"), wrong = snag("Text too small")
        try store.record(real, on: home, job: "Bin Man", verdict: .real, by: .owner)
        try store.record(wrong, on: home, job: "Bin Man", verdict: .notASnag, by: .owner)
        try store.recordMissed("The sidebar\ndivider is doubled", on: home, job: "Bin Man")

        let kept = store.load()
        XCTAssertEqual(kept.map(\.verdict), [.real, .notASnag, .missed])
        XCTAssertEqual(kept[2].title, "The sidebar divider is doubled")
        XCTAssertEqual(kept[0].said, "Button off centre: Detail.")
        XCTAssertEqual(kept[2].said, "The sidebar divider is doubled")
        // One copy for the screen, and it outlives the original.
        XCTAssertEqual(Set(kept.map(\.image)).count, 1)
        try FileManager.default.removeItem(atPath: home.imagePath)
        XCTAssertTrue(FileManager.default.fileExists(atPath: store.screens.appendingPathComponent(kept[0].image).path))
        XCTAssertEqual(RulingStore.tally(kept), "1 real, 1 not a snag, 1 he missed, on 1 screen")
        XCTAssertEqual(RulingStore.tally([]), "None yet")
    }

    /// A snag a look again ticks off is kept with the picture he raised it on. The new capture is the
    /// fixed screen: a "real fault" case whose picture doesn't show the fault can't mark anything.
    func testALookAgainKeepsThePictureFromBeforeTheFix() throws {
        var before = room()
        let gone = snag("Button off centre"), stays = snag("Text too small"), unasked = snag("Clipped title")
        before.snags = [gone, stays, unasked]
        var after = before
        let fresh = folder.appendingPathComponent("recapture.png")
        try Data([9, 9, 9]).write(to: fresh)
        after.imagePath = fresh.path
        after.snags[0].status = .fixed
        // Fixed already, by the owner, before this look again: not this look again's to record.
        after.snags[2].status = .fixed

        let decisions = RulingStore.tickedOff(before: before, after: after, asked: [gone.id, stays.id], job: "Bin Man")
        XCTAssertEqual(decisions.map(\.snag.id), [gone.id])
        XCTAssertEqual(decisions.first?.room.imagePath, before.imagePath)
        try store.record(decisions)
        // The old capture is cleared away once the new one is in, as the app does.
        try FileManager.default.removeItem(atPath: before.imagePath)

        let kept = try XCTUnwrap(store.load().first)
        XCTAssertEqual(kept.verdict, .real)
        XCTAssertEqual(kept.by, .lookAgain)
        XCTAssertEqual(kept.pictureFromBefore, true)
        XCTAssertEqual(try Data(contentsOf: store.screens.appendingPathComponent(kept.image)), Data([1, 2, 3]))
    }

    /// One screen can be captured more than once. Each ruling keeps the picture it was made on.
    func testEachPictureOfAScreenIsKeptApart() throws {
        var home = room()
        let first = snag("Button off centre"), second = snag("Text too small"), third = snag("Clipped title")
        try store.record(first, on: home, job: "Bin Man", verdict: .notASnag, by: .owner)
        try store.record(second, on: home, job: "Bin Man", verdict: .notASnag, by: .owner)
        let fresh = folder.appendingPathComponent("recapture.png")
        try Data([9, 9, 9]).write(to: fresh)
        home.imagePath = fresh.path
        try store.record(third, on: home, job: "Bin Man", verdict: .real, by: .owner)

        let kept = store.load()
        XCTAssertEqual(kept[0].image, kept[1].image)
        XCTAssertNotEqual(kept[0].image, kept[2].image)
        XCTAssertEqual(try Data(contentsOf: store.screens.appendingPathComponent(kept[0].image)), Data([1, 2, 3]))
        XCTAssertEqual(try Data(contentsOf: store.screens.appendingPathComponent(kept[2].image)), Data([9, 9, 9]))
        XCTAssertTrue(kept.allSatisfy { $0.image.hasPrefix(home.id.uuidString) })
        XCTAssertEqual(RulingStore.tally(kept), "1 real, 2 not a snag, 0 he missed, on 2 screens")

        // A copy kept under the room's id alone, as before this, is used again while the picture is the same.
        let old = room("Bin Man – 2")
        try FileManager.default.copyItem(atPath: old.imagePath, toPath: store.screens.appendingPathComponent("\(old.id.uuidString).png").path)
        try store.record(first, on: old, job: "Bin Man", verdict: .real, by: .owner)
        XCTAssertEqual(store.load().last?.image, "\(old.id.uuidString).png")
    }

    /// Rulings a look again made before it kept the earlier picture can't be marked against: their
    /// picture is of the fixed screen. They stay on file and are left out of a run.
    func testRulingsKeptWithTheFixedPictureAreLeftOutOfARun() throws {
        let saved = """
        [{"at":"2026-12-15T21:21:03Z","by":"lookAgain","detail":"d","id":"\(UUID().uuidString)","image":"a.png","job":"j","title":"Old","verdict":"real"},
         {"at":"2026-12-15T21:21:03Z","by":"lookAgain","detail":"d","id":"\(UUID().uuidString)","image":"b.png","job":"j","title":"New","verdict":"real","pictureFromBefore":true},
         {"at":"2026-12-15T21:21:03Z","by":"owner","detail":"d","id":"\(UUID().uuidString)","image":"a.png","job":"j","title":"His","verdict":"real"},
         {"at":"2026-12-15T21:21:03Z","by":"owner","detail":"d","id":"\(UUID().uuidString)","image":"a.png","job":"j","title":"Not","verdict":"notASnag"}]
        """
        try FileManager.default.createDirectory(at: store.folder, withIntermediateDirectories: true)
        try Data(saved.utf8).write(to: store.file)
        let rulings = store.load()
        XCTAssertEqual(rulings.count, 4)
        XCTAssertNil(rulings[0].pictureFromBefore)

        let sorted = Scorecard.usable(rulings)
        XCTAssertEqual(sorted.usable.map(\.title), ["New", "His", "Not"])
        XCTAssertEqual(sorted.leftOut.map(\.title), ["Old"])
        XCTAssertEqual(Scorecard.leftOutLine(sorted.leftOut),
                       "Left out: 1 ticked off by a look again and kept with the picture from after the fix, which no longer shows it.")
        XCTAssertNil(Scorecard.leftOutLine([]))
    }

    func testDecidingAgainReplacesAndReopeningForgets() throws {
        let home = room()
        let one = snag("Button off centre")
        try store.record(one, on: home, job: "Bin Man", verdict: .real, by: .lookAgain)
        try store.record(one, on: home, job: "Bin Man", verdict: .notASnag, by: .owner)
        XCTAssertEqual(store.load().map(\.verdict), [.notASnag])
        XCTAssertEqual(store.load().first?.by, .owner)
        store.forget(one.id)
        XCTAssertTrue(store.load().isEmpty)
        // A screenshot that has gone: nothing is kept, and it says so.
        XCTAssertThrowsError(try store.record(one, on: Room(imagePath: "/nope/x.png"), job: "j", verdict: .real, by: .owner))
        XCTAssertTrue(store.load().isEmpty)
    }

    func testTheInspectorIsMarkedAgainstRulings() async throws {
        let home = room(), other = room("Bin Man – 2")
        let real = snag("Button off centre"), wrong = snag("Text too small"), lost = snag("Clipped title")
        try store.record(real, on: home, job: "Bin Man", verdict: .real, by: .owner)
        try store.record(wrong, on: home, job: "Bin Man", verdict: .notASnag, by: .owner)
        try store.recordMissed("Divider is doubled", on: home, job: "Bin Man")
        try store.record(lost, on: other, job: "Bin Man", verdict: .real, by: .lookAgain)

        let inspected = Counter()
        let results = await Scorecard.score(
            rulings: store.load(), screens: store.screens, maxAtOnce: 1,
            inspect: { path in
                await inspected.add()
                // The second screen comes back clean this time.
                return path.contains(other.id.uuidString) ? [] : [Scorecard.Found(title: "Button off centre", detail: "", severity: .minor),
                                                                  Scorecard.Found(title: "Divider is doubled", detail: "", severity: .minor)]
            },
            judge: { said, snags in
                let hit = snags.contains { said.hasPrefix($0.title) }
                return Scorecard.Verdict(hit: hit, rank: hit ? 1 : nil, why: hit ? "Same fault." : "Not listed.")
            })
        let count = await inspected.value
        XCTAssertEqual(count, 2, "one inspection a screen, however many rulings are on it")
        XCTAssertEqual(results.map { $0.rulings.count }, [3, 1])

        let summary = Scorecard.summariseRulings(results)
        XCTAssertEqual(summary.real, 2)
        XCTAssertEqual(summary.realRaised, 1, "the clipped title was lost")
        XCTAssertEqual(summary.missed, 1)
        XCTAssertEqual(summary.missedRaised, 1)
        XCTAssertEqual(summary.dismissed, 1)
        XCTAssertEqual(summary.dismissedRaised, 0)
        XCTAssertEqual(summary.errored, 0)

        let calls = Scorecard.rulingCalls(store.load())
        XCTAssertEqual(calls.screens, 2)
        XCTAssertEqual(calls.judges, 4)
        let report = Scorecard.markdown(for: Scorecard.RulingRun(startedAt: Date(), taste: "t", summary: summary, results: results))
        XCTAssertTrue(report.contains("Real faults still raised: **1 of 2**"))
        XCTAssertTrue(report.contains("Dismissed things raised again: **0 of 1**"))
    }

    func testAFailedInspectionIsLeftOutOfTheCounts() async throws {
        try store.record(snag("Button off centre"), on: room(), job: "Bin Man", verdict: .real, by: .owner)
        struct Down: Error {}
        let results = await Scorecard.score(rulings: store.load(), screens: store.screens,
                                            inspect: { _ in throw Down() },
                                            judge: { _, _ in Scorecard.Verdict(hit: true, why: "") })
        let summary = Scorecard.summariseRulings(results)
        XCTAssertEqual(summary.real, 0)
        XCTAssertEqual(summary.errored, 1)
    }

    func testAJobsInspectionsAreRemindedOfItsOwnNewestDismissals() {
        func ruling(_ title: String, job: String, _ verdict: Ruling.Verdict, at seconds: TimeInterval) -> Ruling {
            Ruling(id: UUID(), image: "a.png", screen: nil, job: job, title: title, detail: "d", verdict: verdict,
                   by: .owner, at: Date(timeIntervalSince1970: seconds))
        }
        var rulings = (1...20).map { ruling("Thing \($0)", job: "Dashbar", .notASnag, at: TimeInterval($0)) }.reversed() as [Ruling]
        rulings.append(ruling("Real one", job: "Dashbar", .real, at: 50))
        rulings.append(ruling("Other", job: "Bin Man", .notASnag, at: 5))
        let reminders = Scorecard.reminders(from: rulings)
        XCTAssertEqual(reminders["Dashbar"]?.count, Rubric.maxNotSnagsInPrompt)
        XCTAssertEqual(reminders["Dashbar"]?.first, "Thing 6: d")
        XCTAssertEqual(reminders["Dashbar"]?.last, "Thing 20: d")
        XCTAssertEqual(reminders["Bin Man"], ["Other: d"])
    }
}

private actor Counter {
    private(set) var value = 0
    func add() { value += 1 }
}
