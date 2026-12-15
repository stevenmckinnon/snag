import XCTest
@testable import SnagCore

final class SnagCoreTests: XCTestCase {
    func testParsesTheSnagListOutOfClaudesReply() throws {
        let json = """
        {"type":"result","subtype":"success","is_error":false,"num_turns":3,"result":"done",
         "structured_output":{"screen":"Settings, Sources card","snags":[
           {"title":"Gap between icon and title","detail":"The title sits far from its icon.","severity":"major","box":{"x":0.15,"y":0.36,"w":0.5,"h":0.2}}]}}
        """
        let reply = try ClaudeCLI.parse(Data(json.utf8))
        XCTAssertEqual(reply.screen, "Settings, Sources card")
        XCTAssertEqual(reply.snags.count, 1)
        XCTAssertEqual(reply.snags[0].severity, .major)
    }

    func testAnErrorReplyCarriesClaudesOwnWords() {
        let json = #"{"is_error":true,"result":"Not signed in"}"#
        XCTAssertThrowsError(try ClaudeCLI.parse(Data(json.utf8))) { error in
            XCTAssertEqual(error as? ClaudeCLI.Failure, .failed("Not signed in"))
        }
    }

    func testAReplyWithNoSnagListIsUnreadable() {
        XCTAssertThrowsError(try ClaudeCLI.parse(Data(#"{"is_error":false,"result":"hello"}"#.utf8))) { error in
            XCTAssertEqual(error as? ClaudeCLI.Failure, .unreadableReply)
        }
        XCTAssertThrowsError(try ClaudeCLI.parse(Data("not json".utf8)))
    }

    func testClaudeCanOnlyReadAndIsNeverAsked() {
        let args = ClaudeCLI.arguments(schema: "{}")
        func value(after flag: String) -> String? {
            args.firstIndex(of: flag).map { args[$0 + 1] }
        }
        XCTAssertEqual(value(after: "--tools"), "Read")
        XCTAssertEqual(value(after: "--allowedTools"), "Read")
        XCTAssertEqual(value(after: "--permission-mode"), "dontAsk")
        XCTAssertEqual(value(after: "--setting-sources"), "")
        XCTAssertTrue(args.contains("--strict-mcp-config"))
        XCTAssertTrue(args.contains("--no-session-persistence"))
        XCTAssertFalse(args.contains("--model"))
        XCTAssertEqual(ClaudeCLI.arguments(schema: "{}", model: "sonnet").suffix(2), ["--model", "sonnet"])
    }

    func testFindsClaudeWhereItInstallsItself() {
        let found = ClaudeCLI.locate(home: "/Users/x") { $0 == "/opt/homebrew/bin/claude" }
        XCTAssertEqual(found, "/opt/homebrew/bin/claude")
        XCTAssertNil(ClaudeCLI.locate(home: "/Users/x") { _ in false })
    }

    func testBoxesAreKeptOnThePicture() {
        let box = Box(x: 0.9, y: -0.2, w: 0.5, h: 2).clamped
        XCTAssertEqual(box.x, 0.9, accuracy: 0.0001)
        XCTAssertEqual(box.y, 0)
        XCTAssertEqual(box.w, 0.1, accuracy: 0.0001)
        XCTAssertEqual(box.h, 1)
        XCTAssertEqual(Box(x: .nan, y: 0.5, w: 0.1, h: 0.1).clamped.x, 0)
    }

    func testARoomTakesAtMostFourSnagsAndIsDone() {
        let found = ClaudeCLI.Reply.Found(title: "t", detail: "d", severity: .minor, box: Box(x: 0, y: 0, w: 2, h: 0.1))
        var room = Room(imagePath: "/tmp/home.png")
        room.take(ClaudeCLI.Reply(screen: "Home", snags: Array(repeating: found, count: 7)))
        XCTAssertEqual(room.snags.count, Rubric.maxSnagsPerRoom)
        XCTAssertEqual(room.snags[0].box.w, 1)
        XCTAssertEqual(room.state, .done)
        XCTAssertEqual(room.label, "home")
    }

    func testThePromptNamesTheImageAndWhatToLeaveAlone() {
        let plain = Rubric().prompt(imagePath: "/shots/home.png")
        XCTAssertTrue(plain.contains("/shots/home.png"))
        XCTAssertFalse(plain.contains("not snags"))
        // A slice further down a page is cut at the top as well as the bottom, and a carousel at a side:
        // the cut is not a snag. What else is wrong in the visible part is, and so is a lone title or
        // control that overflows a side (a simulator screenshot is the whole screen).
        XCTAssertTrue(plain.contains(Rubric.edgeRule))
        for words in ["top or bottom edge", "list or carousel", "anything else wrong in the part you can see still is", "cut off at a side edge"] {
            XCTAssertTrue(Rubric.edgeRule.contains(words), words)
        }
        XCTAssertFalse(Rubric.edgeRule.contains("any edge"))
        XCTAssertFalse(Rubric.edgeRule.contains("only what is in full view"))

        let many = (1...60).map { "dismissed \($0)" }
        let taught = Rubric(notSnags: many).prompt(imagePath: "/shots/home.png")
        XCTAssertTrue(taught.contains("- dismissed 60"))
        XCTAssertFalse(taught.contains("- dismissed 20\n"), "only the most recent dismissals go in")
    }

    func testNotSnagsAreRememberedOnce() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("snag-\(UUID().uuidString)/not-snags.json")
        let store = NotSnagStore(file: file)
        let snag = Snag(title: "Tiny logo", detail: "The logo is small.", severity: .minor, box: Box(x: 0, y: 0, w: 0.1, h: 0.1))
        try store.add(snag)
        try store.add(snag)
        XCTAssertEqual(store.load(), ["Tiny logo: The logo is small."])
    }

    func testSignOffNeedsEveryRoomDoneAndNothingOpen() {
        let snag = Snag(title: "t", detail: "d", severity: .major, box: Box(x: 0, y: 0, w: 0.1, h: 0.1))
        var round = WalkRound(rooms: [Room(imagePath: "/a.png", snags: [snag], state: .done)])
        XCTAssertFalse(round.canSignOff)
        round.rooms[0].snags[0].status = .notASnag
        XCTAssertTrue(round.canSignOff)
        round.rooms.append(Room(imagePath: "/b.png"))
        XCTAssertFalse(round.canSignOff)
        XCTAssertFalse(WalkRound().canSignOff)
    }

    func testTheJobSheetListsOnlyOpenSnags() {
        let open = Snag(title: "Gap", detail: "Too wide.", severity: .major, box: Box(x: 0.1, y: 0.2, w: 0.5, h: 0.25))
        let gone = Snag(title: "Dismissed", detail: "x", severity: .minor, box: Box(x: 0, y: 0, w: 0.1, h: 0.1), status: .notASnag)
        let round = WalkRound(rooms: [
            Room(imagePath: "/s/home.png", screen: "iPhone, Home", snags: [open, gone], state: .done),
            Room(imagePath: "/s/clean.png", screen: "iPhone, Search", state: .done),
        ])
        let sheet = JobSheet.markdown(for: round)
        XCTAssertTrue(sheet.contains("## iPhone, Home"))
        XCTAssertTrue(sheet.contains("1. **Gap** (major). Too wide. Region: x 10%, y 20%, 50% wide, 25% tall."))
        XCTAssertFalse(sheet.contains("Dismissed"))
        XCTAssertFalse(sheet.contains("iPhone, Search"))
        XCTAssertEqual(JobSheet.markdown(for: WalkRound()), "No open snags.")
    }

    func testReadsBootedSimulators() {
        let json = """
        {"devices":{"com.apple.CoreSimulator.SimRuntime.iOS-27-2":[
          {"udid":"A","name":"iPhone 18 Pro","state":"Booted"},{"udid":"B","name":"iPad Air","state":"Shutdown"}],
          "com.apple.CoreSimulator.SimRuntime.tvOS-27-2":[{"udid":"C","name":"Apple TV 4K","state":"Booted"}]}}
        """
        let devices = SimulatorCapture.parseBooted(Data(json.utf8))
        XCTAssertEqual(devices.map(\.name), ["Apple TV 4K", "iPhone 18 Pro"])
        XCTAssertEqual(SimulatorCapture.parseBooted(Data("nope".utf8)), [])
    }

    func testCollectsImagesFromFilesAndFolders() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("snag-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        for name in ["b10.png", "b2.png", "notes.txt"] {
            try Data().write(to: dir.appendingPathComponent(name))
        }
        let found = ImageFiles.collect(from: [dir, dir.appendingPathComponent("notes.txt")])
        XCTAssertEqual(found.map(\.lastPathComponent), ["b2.png", "b10.png"])
    }

    // MARK: Scorecard

    func testTheJudgeGetsNoToolsAndIsNeverAsked() {
        let args = ClaudeCLI.arguments(schema: "{}", tools: [])
        func value(after flag: String) -> String? {
            args.firstIndex(of: flag).map { args[$0 + 1] }
        }
        XCTAssertEqual(value(after: "--tools"), "")
        XCTAssertFalse(args.contains("--allowedTools"))
        XCTAssertFalse(args.contains("Read"))
        XCTAssertEqual(value(after: "--permission-mode"), "dontAsk")
        XCTAssertEqual(value(after: "--setting-sources"), "")
        XCTAssertTrue(args.contains("--strict-mcp-config"))
        XCTAssertTrue(args.contains("--no-session-persistence"))
    }

    func testReadsTheJudgesVerdictOutOfClaudesReply() throws {
        let hit = #"{"is_error":false,"result":"","structured_output":{"hit":true,"rank":2,"why":"Same gap."}}"#
        XCTAssertEqual(try ClaudeCLI.decode(Data(hit.utf8), as: Scorecard.Verdict.self), Scorecard.Verdict(hit: true, rank: 2, why: "Same gap."))
        let miss = #"{"structured_output":{"hit":false,"rank":null,"why":"Different element."}}"#
        XCTAssertNil(try ClaudeCLI.decode(Data(miss.utf8), as: Scorecard.Verdict.self).rank)
    }

    func testTheJudgeIsToldTheOwnersWordsAndTheNumberedSnags() {
        let prompt = Scorecard.judgePrompt(said: "cast border needs rounded", snags: [
            Scorecard.Found(title: "Square cast tiles", detail: "The cast photos have square corners.", severity: .minor),
            Scorecard.Found(title: "Tight margin", detail: "The row touches the edge.", severity: .minor),
        ])
        XCTAssertTrue(prompt.contains("cast border needs rounded"))
        XCTAssertTrue(prompt.contains("1. Square cast tiles: The cast photos have square corners."))
        XCTAssertTrue(prompt.contains("2. Tight margin: The row touches the edge."))
        XCTAssertTrue(prompt.contains("same element AND the same fault"))
    }

    func testReadsACasesFile() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("snag-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let file = dir.appendingPathComponent("cases.json")
        try Data(#"[{"id":"case-01","image":"case-01.png","said":"gap is off","kind":"fault"},{"id":"case-02","image":"b.png","said":"looks good","kind":"control"}]"#.utf8).write(to: file)
        let cases = try Scorecard.loadCases(from: file)
        XCTAssertEqual(cases, [
            Scorecard.Case(id: "case-01", image: "case-01.png", said: "gap is off", kind: .fault),
            Scorecard.Case(id: "case-02", image: "b.png", said: "looks good", kind: .control),
        ])
    }

    private func snags(_ count: Int) -> [Scorecard.Found] {
        (0..<count).map { Scorecard.Found(title: "Snag \($0 + 1)", detail: "d", severity: .minor) }
    }

    private var madeUpResults: [Scorecard.CaseResult] {
        [
            // Found first, two extras.
            Scorecard.CaseResult(id: "a", kind: .fault, said: "s", snags: snags(3), hit: true, rank: 1, why: "w"),
            // Found third, three extras.
            Scorecard.CaseResult(id: "b", kind: .fault, said: "s", snags: snags(4), hit: true, rank: 3, why: "w"),
            // Missed, two extras.
            Scorecard.CaseResult(id: "c", kind: .fault, said: "s", snags: snags(2), hit: false, why: "w"),
            // Missed with nothing raised.
            Scorecard.CaseResult(id: "d", kind: .fault, said: "s", hit: false, why: "w"),
            // Errored: counts nowhere but the error list.
            Scorecard.CaseResult(id: "e", kind: .fault, said: "s", snags: snags(4), error: "Judge: timed out"),
            Scorecard.CaseResult(id: "f", kind: .control, said: "looks good", snags: snags(2)),
            Scorecard.CaseResult(id: "g", kind: .control, said: "fine"),
            Scorecard.CaseResult(id: "h", kind: .vague, said: "rubbish", snags: snags(4)),
        ]
    }

    func testTheSummaryCountsFoundExtrasAndFalseAlarms() {
        let summary = Scorecard.summarise(madeUpResults)
        XCTAssertEqual(summary.faults, 4)
        XCTAssertEqual(summary.found, 2)
        XCTAssertEqual(summary.foundFirst, 1)
        XCTAssertEqual(summary.missed, ["c", "d"])
        XCTAssertEqual(summary.extras, 7)
        XCTAssertEqual(summary.extrasPerScreen, 1.75, accuracy: 0.0001)
        XCTAssertEqual(summary.controls, 2)
        XCTAssertEqual(summary.falseAlarms, 1)
        XCTAssertEqual(summary.falseAlarmSnags, 2)
        XCTAssertEqual(summary.vague, 1)
        XCTAssertEqual(summary.errored, ["e"])
    }

    func testAnEmptyScorecardSumsToNothing() {
        let summary = Scorecard.summarise([])
        XCTAssertEqual(summary.faults, 0)
        XCTAssertEqual(summary.extrasPerScreen, 0)
        XCTAssertEqual(summary.missed, [])
    }

    func testAJudgesRankIsDroppedUnlessItPointsAtASnag() {
        XCTAssertEqual(Scorecard.checked(Scorecard.Verdict(hit: true, rank: 2, why: "w"), snagCount: 3).rank, 2)
        XCTAssertNil(Scorecard.checked(Scorecard.Verdict(hit: true, rank: 5, why: "w"), snagCount: 3).rank)
        XCTAssertNil(Scorecard.checked(Scorecard.Verdict(hit: true, rank: 0, why: "w"), snagCount: 3).rank)
        XCTAssertNil(Scorecard.checked(Scorecard.Verdict(hit: false, rank: 1, why: "w"), snagCount: 3).rank)
    }

    func testOnlyFaultCasesWithSnagsGoToTheJudge() async {
        let cases = [
            Scorecard.Case(id: "fault", image: "fault.png", said: "gap", kind: .fault),
            Scorecard.Case(id: "empty", image: "empty.png", said: "gap", kind: .fault),
            Scorecard.Case(id: "control", image: "control.png", said: "looks good", kind: .control),
            Scorecard.Case(id: "vague", image: "vague.png", said: "rubbish", kind: .vague),
            Scorecard.Case(id: "broken", image: "broken.png", said: "gap", kind: .fault),
            Scorecard.Case(id: "unjudged", image: "unjudged.png", said: "no verdict", kind: .fault),
        ]
        let many = snags(6)
        let results = await Scorecard.run(
            cases: cases, relativeTo: URL(fileURLWithPath: "/shots/set", isDirectory: true),
            inspect: { path in
                if path == "/shots/set/broken.png" { throw ClaudeCLI.Failure.failed("Not signed in") }
                return path == "/shots/set/empty.png" ? [] : many
            },
            judge: { said, listed in
                if said == "no verdict" { throw ClaudeCLI.Failure.unreadableReply }
                XCTAssertEqual(said, "gap")
                XCTAssertEqual(listed.count, Rubric.maxSnagsPerRoom, "only the snags the owner would see are judged")
                return Scorecard.Verdict(hit: true, rank: 2, why: "Same gap.")
            }
        )
        XCTAssertEqual(results.map(\.id), cases.map(\.id), "results keep the order of the cases file")
        XCTAssertEqual(results[0].hit, true)
        XCTAssertEqual(results[0].rank, 2)
        XCTAssertEqual(results[1].hit, false)
        XCTAssertEqual(results[1].why, "The inspector listed no snags.")
        XCTAssertNil(results[2].hit)
        XCTAssertEqual(results[2].snags.count, Rubric.maxSnagsPerRoom)
        XCTAssertNil(results[3].hit)
        XCTAssertEqual(results[4].error, "Inspector: Not signed in")
        XCTAssertTrue(results[4].snags.isEmpty)
        XCTAssertEqual(results[5].error?.hasPrefix("Judge: "), true)
        XCTAssertNil(results[5].hit)
    }

    func testRunsAtMostThreeCasesAtATime() async {
        final class Gauge: @unchecked Sendable {
            private let lock = NSLock()
            private var running = 0
            private(set) var peak = 0
            func enter() { lock.lock(); running += 1; peak = max(peak, running); lock.unlock() }
            func leave() { lock.lock(); running -= 1; lock.unlock() }
        }
        let gauge = Gauge()
        let cases = (1...8).map { Scorecard.Case(id: "c\($0)", image: "c\($0).png", said: "s", kind: .control) }
        let results = await Scorecard.run(
            cases: cases, relativeTo: URL(fileURLWithPath: "/shots", isDirectory: true),
            inspect: { _ in
                gauge.enter()
                try? await Task.sleep(nanoseconds: 20_000_000)
                gauge.leave()
                return []
            },
            judge: { _, _ in Scorecard.Verdict(hit: false, why: "") }
        )
        XCTAssertEqual(results.count, 8)
        XCTAssertEqual(gauge.peak, Scorecard.maxAtOnce)
    }

    func testTheReportLeadsWithTheSummaryAndCarriesTheTaste() {
        let run = Scorecard.Run(startedAt: Date(timeIntervalSince1970: 0), casesFile: "/sets/cases.json", taste: "- Spacing: even gaps.", results: madeUpResults)
        let report = Scorecard.markdown(for: run)
        XCTAssertTrue(report.contains("- Faults found: **2 of 4**"))
        XCTAssertTrue(report.contains("- Found as the first-listed snag: 1"))
        XCTAssertTrue(report.contains("7, 1.8 per screen") || report.contains("7, 1.7 per screen"))
        XCTAssertTrue(report.contains("1 of 2 control screens came back with snags (2 snags)"))
        XCTAssertTrue(report.contains("- Missed: c, d"))
        XCTAssertTrue(report.contains("| b | fault | s | found (snag 3) | 1. Snag 1<br>2. Snag 2<br>3. Snag 3<br>4. Snag 4 | w |"))
        XCTAssertTrue(report.contains("| e | fault | s | error |"))
        XCTAssertTrue(report.contains("| f | control | looks good | false alarm (2) |"))
        XCTAssertTrue(report.contains("| g | control | fine | clean | none |  |"))
        XCTAssertTrue(report.contains("```\n- Spacing: even gaps.\n```"))
        let summary = report.range(of: "## Summary")!.lowerBound, table = report.range(of: "## Cases")!.lowerBound
        XCTAssertLessThan(summary, table)
        XCTAssertEqual(Scorecard.cell("a|b\nc"), "a\\|b c")
    }

    func testSavesTheReportAndTheResultsUnderATimestamp() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("snag-\(UUID().uuidString)/runs")
        let run = Scorecard.Run(startedAt: Date(), casesFile: "/sets/cases.json", taste: "taste", results: madeUpResults)
        let saved = try Scorecard.save(run, to: dir)
        XCTAssertTrue(saved.report.lastPathComponent.hasPrefix("scorecard-20"))
        XCTAssertEqual(saved.report.deletingPathExtension().lastPathComponent, saved.json.deletingPathExtension().lastPathComponent)
        XCTAssertEqual(try String(contentsOf: saved.report, encoding: .utf8), Scorecard.markdown(for: run))
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let back = try decoder.decode(Scorecard.Run.self, from: Data(contentsOf: saved.json))
        XCTAssertEqual(back.results, run.results)
        XCTAssertEqual(back.summary, run.summary)
        XCTAssertEqual(back.taste, "taste")
    }
}
