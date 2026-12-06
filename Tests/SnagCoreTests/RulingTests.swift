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
