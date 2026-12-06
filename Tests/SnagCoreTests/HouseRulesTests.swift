import XCTest
@testable import SnagCore

final class HouseRulesTests: XCTestCase {
    private var folder: URL!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("snag-house-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder.appendingPathComponent("docs"), withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: folder)
    }

    func testLinesLoseTheirBulletsBlanksAndAnythingPastTheLimit() {
        XCTAssertEqual(HouseRules.lines("- The nav is see-through.\n\n  * Sample data in the mockup\n## Corners match "),
                       ["The nav is see-through.", "Sample data in the mockup", "Corners match"])
        let many = (1...30).map { "Rule \($0)" }.joined(separator: "\n")
        XCTAssertEqual(HouseRules.lines(many).count, HouseRules.maxLines)
        XCTAssertEqual(HouseRules.lines(many).last, "Rule 20")
        XCTAssertEqual(HouseRules.count(many), 30)
        XCTAssertEqual(HouseRules.lines(nil), [])
    }

    func testAnInspectionIsToldTheJobsHouseRulesAndOnlyWhenThereAreSome() {
        let plain = Rubric().prompt(imagePath: "/tmp/a.png")
        XCTAssertFalse(plain.contains("says about this app's design"))
        let told = Rubric(houseRules: "The nav bar is see-through on purpose.\n").prompt(imagePath: "/tmp/a.png")
        XCTAssertTrue(told.contains("What the owner says about this app's design:\n- The nav bar is see-through on purpose."))
        // They don't excuse anything they don't mention.
        XCTAssertTrue(told.contains("anything else that looks wrong is still a snag"))
    }

    func testHouseRulesComeBeforeTheDismissals() throws {
        let prompt = Rubric(notSnags: ["Tiny logo: d"], houseRules: "Corners match.").prompt(imagePath: "/tmp/a.png")
        let house = try XCTUnwrap(prompt.range(of: "Corners match."))
        let dismissed = try XCTUnwrap(prompt.range(of: "Tiny logo: d"))
        XCTAssertLessThan(house.lowerBound, dismissed.lowerBound)
    }

    func testAJobKeepsItsHouseRulesAndAnOlderJobHasNone() throws {
        var book = JobBook(jobs: [Job(name: "Dashbar"), Job(name: "Bin Man")])
        let dashbar = book.jobs[0].id
        book.setHouseRules("  The nav is see-through.\n", for: dashbar)
        let back = try JSONDecoder().decode(JobBook.self, from: JSONEncoder().encode(book))
        XCTAssertEqual(back.job(dashbar)?.houseRules, "The nav is see-through.")
        XCTAssertNil(back.jobs[1].houseRules)
        // Saving nothing clears them.
        book.setHouseRules("  \n", for: dashbar)
        XCTAssertNil(book.job(dashbar)?.houseRules)
        // A job saved before house rules reads back without any.
        let old = #"{"id":"\#(UUID().uuidString)","name":"Old","round":{"rooms":[]}}"#
        XCTAssertNil(try JSONDecoder().decode(Job.self, from: Data(old.utf8)).houseRules)
    }

    func testDesignDocumentsAreFoundAtTheTopAndInDocs() throws {
        try "x".write(to: folder.appendingPathComponent("DESIGN.md"), atomically: true, encoding: .utf8)
        try "x".write(to: folder.appendingPathComponent("docs/design-system.md"), atomically: true, encoding: .utf8)
        try "x".write(to: folder.appendingPathComponent("README.md"), atomically: true, encoding: .utf8)
        XCTAssertEqual(HouseRules.documents(in: folder.path).map(\.lastPathComponent), ["DESIGN.md", "design-system.md"])
        XCTAssertEqual(HouseRules.documents(in: nil), [])
        XCTAssertEqual(HouseRules.documents(in: folder.appendingPathComponent("gone").path), [])
    }

    func testAShortDocumentIsTakenAsItIsWithoutACall() async throws {
        let file = folder.appendingPathComponent("DESIGN.md")
        try "# Design\n- The nav is see-through.\n- Corners match.\n".write(to: file, atomically: true, encoding: .utf8)
        let lines = try await HouseRules.importing(file, existing: "corners match.") { _, _ in
            XCTFail("A short document needs no call")
            return []
        }
        XCTAssertEqual(lines, ["Design", "The nav is see-through."])
    }

    func testALongDocumentIsSummedUpAndRepeatsAreDropped() async throws {
        let file = folder.appendingPathComponent("DESIGN.md")
        try (1...60).map { "Line \($0) of the document." }.joined(separator: "\n").write(to: file, atomically: true, encoding: .utf8)
        let lines = try await HouseRules.importing(file, existing: "The nav is see-through.") { prompt, _ in
            XCTAssertTrue(prompt.contains("Line 60 of the document."))
            XCTAssertTrue(prompt.contains("The nav is see-through."))
            return ["- The nav is see-through.", "Sample data\nin the mockup.", "Sample data in the mockup.", ""]
        }
        XCTAssertEqual(lines, ["Sample data in the mockup."])
    }

    func testAFileThatIsNotTextOrIsEmptySaysSo() async throws {
        let empty = folder.appendingPathComponent("design.md")
        try "\n\n".write(to: empty, atomically: true, encoding: .utf8)
        do {
            _ = try await HouseRules.importing(empty, existing: "")
            XCTFail("Expected a failure")
        } catch { XCTAssertEqual(error as? HouseRules.Failure, .empty("design.md")) }
        let binary = folder.appendingPathComponent("logo.png")
        try Data([0xFF, 0xD8, 0xFF, 0xFE, 0x00]).write(to: binary)
        do {
            _ = try await HouseRules.importing(binary, existing: "")
            XCTFail("Expected a failure")
        } catch { XCTAssertEqual(error as? HouseRules.Failure, .unreadable("logo.png")) }
    }

    func testImportedLinesGoOnTheEnd() {
        XCTAssertEqual(HouseRules.adding(["B", "C"], to: "A\n"), "A\nB\nC")
        XCTAssertEqual(HouseRules.adding(["B"], to: ""), "B")
        XCTAssertEqual(HouseRules.adding([], to: " A "), "A")
    }
}
