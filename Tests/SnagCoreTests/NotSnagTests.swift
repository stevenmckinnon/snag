import XCTest
@testable import SnagCore

final class NotSnagTests: XCTestCase {
    private var folder: URL!
    private var store: NotSnagStore!
    private let dashbar = UUID(), binMan = UUID()

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("snag-notsnag-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        store = NotSnagStore(file: folder.appendingPathComponent("not-snags.json"))
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: folder)
    }

    private func snag(_ title: String) -> Snag {
        Snag(title: title, detail: "d", severity: .minor, box: Box(x: 0, y: 0, w: 0.1, h: 0.1))
    }

    func testAnEarlierListOfWordsIsReadAsJoblessDismissals() throws {
        try JSONEncoder().encode(["Tiny logo: d", "Grey text: d"]).write(to: store.file)
        XCTAssertEqual(store.entries(), [NotSnagStore.Entry(line: "Tiny logo: d"), NotSnagStore.Entry(line: "Grey text: d")])
        XCTAssertEqual(store.load(), ["Tiny logo: d", "Grey text: d"])
        // Nothing from before jobs is sent to any job's inspection.
        XCTAssertEqual(store.lines(forJob: dashbar), [])
    }

    func testAJobIsOnlyRemindedOfItsOwnDismissals() throws {
        try store.add(snag("Tiny logo"), jobID: dashbar, job: "Dashbar")
        try store.add(snag("Grey text"), jobID: binMan, job: "Bin Man")
        XCTAssertEqual(store.lines(forJob: dashbar), ["Tiny logo: d"])
        XCTAssertEqual(store.lines(forJob: binMan), ["Grey text: d"])
        XCTAssertEqual(store.load().count, 2)
    }

    func testTheSameWordsAreKeptOncePerJob() throws {
        try store.add(snag("Tiny logo"), jobID: dashbar, job: "Dashbar")
        try store.add(snag("Tiny logo"), jobID: dashbar, job: "Dashbar")
        try store.add(snag("Tiny logo"), jobID: binMan, job: "Bin Man")
        XCTAssertEqual(store.entries().count, 2)
    }

    func testAddingToAnEarlierListKeepsWhatWasThere() throws {
        try JSONEncoder().encode(["Tiny logo: d"]).write(to: store.file)
        try store.add(snag("Grey text"), jobID: dashbar, job: "Dashbar")
        XCTAssertEqual(store.load(), ["Tiny logo: d", "Grey text: d"])
        XCTAssertEqual(store.lines(forJob: dashbar), ["Grey text: d"])
    }

    func testForgettingOnOneJobLeavesTheSameWordsOnAnother() throws {
        try store.add(snag("Tiny logo"), jobID: dashbar, job: "Dashbar")
        try store.add(snag("Tiny logo"), jobID: binMan, job: "Bin Man")
        try store.forget("Tiny logo: d", jobID: dashbar)
        XCTAssertEqual(store.lines(forJob: dashbar), [])
        XCTAssertEqual(store.lines(forJob: binMan), ["Tiny logo: d"])
    }

    func testForgettingAJobsDismissalsLeavesTheRest() throws {
        try JSONEncoder().encode(["Old one: d"]).write(to: store.file)
        try store.add(snag("Tiny logo"), jobID: dashbar, job: "Dashbar")
        try store.add(snag("Grey text"), jobID: binMan, job: "Bin Man")
        try store.forgetAll(jobID: dashbar)
        XCTAssertEqual(store.load(), ["Old one: d", "Grey text: d"])
        try store.forgetAll(jobID: nil)
        XCTAssertEqual(store.load(), ["Grey text: d"])
    }

    func testSettingsShowsThemByJobNewestFirstWithTheJoblessLast() throws {
        let entries = [
            NotSnagStore.Entry(line: "old"),
            NotSnagStore.Entry(line: "a1", jobID: dashbar, job: "Dashbar"),
            NotSnagStore.Entry(line: "b1", jobID: binMan, job: "Bin Man"),
            NotSnagStore.Entry(line: "a2", jobID: dashbar, job: "Dashbar"),
        ]
        let groups = NotSnagStore.grouped(entries)
        XCTAssertEqual(groups.map(\.name), ["Dashbar", "Bin Man", "Earlier"])
        XCTAssertEqual(groups[0].lines, ["a2", "a1"])
        XCTAssertEqual(groups[2].lines, ["old"])
        XCTAssertNil(groups[2].jobID)
    }

    func testAnInspectionIsRemindedOfTheMostRecentFewOnly() {
        let many = (1...40).map { "Thing \($0): d" }
        let prompt = Rubric(notSnags: many).prompt(imagePath: "/shots/home.png")
        XCTAssertEqual(Rubric.maxNotSnagsInPrompt, 15)
        XCTAssertFalse(prompt.contains("- Thing 25: d"))
        XCTAssertTrue(prompt.contains("- Thing 26: d"))
        XCTAssertTrue(prompt.contains("- Thing 40: d"))
    }

    // MARK: Summing up

    func testProposedRulesAreTidied() {
        let taste = "- Alignment: things in a row share an edge."
        let rules = Dismissals.tidy([
            .init(rule: "- Text set in a deliberately small size\nfor legal notes", covers: 3),
            .init(rule: "text set in a deliberately small size for legal notes", covers: 2),
            .init(rule: "  ", covers: 1),
            .init(rule: "Things in a row share an edge.", covers: 4),
            .init(rule: "Leave alone: Demo content in a screenshot", covers: -2),
        ], taste: taste)
        XCTAssertEqual(rules, [
            .init(rule: "Text set in a deliberately small size for legal notes", covers: 3),
            .init(rule: "Demo content in a screenshot", covers: 0),
        ])
    }

    func testNoMoreRulesThanTheLimit() {
        let rules = Dismissals.tidy((1...10).map { .init(rule: "Rule \($0)", covers: 2) }, taste: "")
        XCTAssertEqual(rules.count, Dismissals.maxRules)
    }

    func testApprovedRulesJoinTheEndOfTheTaste() {
        let taste = "- Alignment: one margin.\n"
        XCTAssertEqual(Dismissals.adding(["Demo content", " "], to: taste),
                       "- Alignment: one margin.\n- Leave alone: Demo content")
        XCTAssertEqual(Dismissals.adding([], to: taste), taste)
    }

    func testOnlyTheNewestDismissalsAreSentToBeSummedUp() {
        let lines = (1...100).map { "Thing \($0): d" }
        let prompt = Dismissals.prompt(lines: lines, taste: "- Alignment")
        XCTAssertFalse(prompt.contains("- Thing 20: d"))
        XCTAssertTrue(prompt.contains("- Thing 21: d"))
        XCTAssertTrue(prompt.contains("- Thing 100: d"))
    }
}
