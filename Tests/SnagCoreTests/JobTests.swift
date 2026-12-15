import XCTest
@testable import SnagCore

final class JobTests: XCTestCase {
    private let captures = URL(fileURLWithPath: "/support/captures")

    private func room(_ path: String, state: Room.State = .done, snags: Int = 0) -> Room {
        var room = Room(imagePath: path, state: state)
        room.snags = (0..<snags).map { Snag(title: "s\($0)", detail: "", severity: .minor, box: Box(x: 0, y: 0, w: 0.1, h: 0.1)) }
        return room
    }

    // MARK: Which job a screen goes on

    func testScreensFromTheSameAppLandOnTheSameJob() {
        var book = JobBook()
        let first = book.open(source: JobSource.app("Bin Man"), name: "Bin Man")
        book.open.round.rooms.append(room("/a.png"))
        let other = book.open(source: JobSource.app("Marquee"), name: "Marquee")
        XCTAssertNotEqual(first, other)
        XCTAssertEqual(book.open(source: JobSource.app("Bin Man"), name: "Bin Man"), first)
        XCTAssertEqual(book.open.round.rooms.map(\.imagePath), ["/a.png"])
        XCTAssertEqual(book.jobs.map(\.name), ["Bin Man", "Marquee"])
    }

    func testABlankOpenJobBecomesTheNewOneRatherThanBeingLeftBehind() {
        var book = JobBook()
        let blank = book.openID
        XCTAssertEqual(book.open(source: JobSource.site("steve.mn"), name: "steve.mn"), blank)
        XCTAssertEqual(book.jobs.count, 1)
        XCTAssertEqual(book.open.name, "steve.mn")
    }

    func testAnEmptyJobThatHasASourceIsKeptSoItsFolderIsRemembered() {
        var book = JobBook()
        let binMan = book.open(source: JobSource.app("Bin Man"), name: "Bin Man")
        book.setProjectFolder("/code/bin-man", for: binMan)
        book.open(source: JobSource.app("Marquee"), name: "Marquee")
        book.open(source: JobSource.app("Bin Man"), name: "Bin Man")
        XCTAssertEqual(book.open.projectFolder, "/code/bin-man")
        XCTAssertEqual(book.jobs.count, 2)
    }

    func testBlankJobsAreDroppedWhenLeft() {
        var book = JobBook()
        book.open(named: "Resume")
        let resume = book.openID
        book.openNew()
        XCTAssertEqual(book.jobs.count, 2)
        XCTAssertEqual(book.openNew(), book.openID, "a second New job doesn't pile up blanks")
        book.open(resume)
        XCTAssertEqual(book.jobs.map(\.name), ["Resume"])
    }

    func testAJobTheOwnerNamedIsFoundWhateverTheCapitals() {
        var book = JobBook()
        let id = book.open(named: "Resume")
        book.openNew()
        XCTAssertEqual(book.open(named: "  resume "), id)
        // And an app of the same name joins it rather than making "Resume 2".
        XCTAssertEqual(book.open(source: JobSource.app("Resume"), name: "Resume"), id)
        XCTAssertEqual(book.open.source, "app:Resume")
    }

    func testNamesStayDistinctAndRenamingKeepsTheSource() {
        var book = JobBook()
        let app = book.open(source: JobSource.app("Notes"), name: "Notes")
        let site = book.open(source: JobSource.site("notes"), name: "Notes")
        XCTAssertEqual(book.job(site)?.name, "Notes 2")
        XCTAssertTrue(book.rename(app, to: "My notes app"))
        XCTAssertFalse(book.rename(app, to: "   "))
        XCTAssertEqual(book.open(source: JobSource.app("Notes"), name: "Notes"), app, "still the same app's job after a rename")
        XCTAssertEqual(book.open.name, "My notes app")
    }

    func testRemovingTheOpenJobOpensAnotherAndTheLastLeavesABlank() {
        var book = JobBook()
        let a = book.open(named: "A"), b = book.open(named: "B")
        book.remove(b)
        XCTAssertEqual(book.openID, a)
        book.remove(a)
        XCTAssertEqual(book.jobs.count, 1)
        XCTAssertTrue(book.open.isBlank)
    }

    func testBrowsersAndTheSimulatorAreAskedAboutAndAppsAreNot() {
        XCTAssertTrue(JobSource.needsAsking(app: "Safari"))
        XCTAssertTrue(JobSource.needsAsking(app: "Simulator"))
        XCTAssertTrue(JobSource.needsAsking(app: "Aside"))
        XCTAssertFalse(JobSource.needsAsking(app: "Bin Man"))
    }

    func testWhatIsOfferedWhenAsking() {
        XCTAssertEqual(JobSource.suggestion(app: "Safari", title: "Bin Man – Dashboard", jobs: ["Resume", "Bin Man"], open: "Resume"), "Bin Man",
                       "a job named in the window's title wins")
        XCTAssertEqual(JobSource.suggestion(app: "Safari", title: "About", jobs: ["Resume"], open: "Resume"), "Resume")
        XCTAssertEqual(JobSource.suggestion(app: "Aside", title: "Steve McKinnon — Aside", jobs: [], open: ""), "Steve McKinnon")
        XCTAssertEqual(JobSource.suggestion(app: "Simulator", title: "iPhone 16 Pro", jobs: [], open: nil), "", "a device isn't a job")
    }

    // MARK: Answers reach the screen they were for

    func testAnAnswerReachesAScreenOnAJobThatIsNoLongerOpen() {
        var book = JobBook()
        book.open(named: "A")
        let screen = room("/a.png", state: .waiting)
        book.open.round.rooms.append(screen)
        XCTAssertEqual(book.claimNextWaiting()?.id, screen.id)
        book.open(named: "B")
        XCTAssertTrue(book.updateRoom(screen.id) { $0.state = .done })
        XCTAssertEqual(book.room(screen.id)?.state, .done)
        XCTAssertTrue(book.open.round.rooms.isEmpty, "nothing leaked onto the open job")
        XCTAssertFalse(book.updateRoom(UUID()) { $0.state = .done })
    }

    func testTheOpenJobsScreensAreLookedAtFirstAndStoppedOnesGoBackInTheQueue() {
        var book = JobBook()
        book.open(named: "A")
        let a = room("/a.png", state: .waiting)
        book.open.round.rooms.append(a)
        book.open(named: "B")
        let b = room("/b.png", state: .waiting)
        book.open.round.rooms.append(b)
        XCTAssertEqual(book.claimNextWaiting()?.id, b.id)
        XCTAssertEqual(book.claimNextWaiting()?.id, a.id)
        XCTAssertNil(book.claimNextWaiting())
        XCTAssertFalse(book.hasWaiting)
        book.requeueInspecting()
        XCTAssertTrue(book.hasWaiting)
        book.failWaiting("no")
        XCTAssertEqual(book.room(a.id)?.state, .failed("no"))
    }

    // MARK: Coming from one list

    func testOneListIsSortedByTheAppEachScreenCameFrom() {
        let round = WalkRound(rooms: [
            room("/support/captures/2026-12-06T00-18-45Z/Aside – 1.png", snags: 3),
            room("/support/captures/2026-12-06T00-18-45Z/Aside – 2 – recheck 1796517000.png", snags: 1),
            room("/Users/x/Desktop/shot.png", snags: 2),
            room("/support/captures/2026-12-06T00-41-36Z/Bin Man – 1.png", snags: 2),
        ], signedOffAt: Date())
        let book = JobBook(sorting: round, capturesFolder: captures)
        XCTAssertEqual(book.jobs.map(\.name), ["Aside", JobBook.earlierName, "Bin Man"])
        XCTAssertEqual(book.jobs.map(\.round.rooms.count), [2, 1, 1])
        XCTAssertEqual(book.jobs.reduce(0) { $0 + $1.round.openCount }, round.openCount, "nothing lost")
        XCTAssertNil(book.jobs[0].source, "a browser's job isn't fed unasked")
        XCTAssertEqual(book.jobs[2].source, "app:Bin Man")
        XCTAssertTrue(book.jobs.allSatisfy { $0.projectFolder == nil && $0.round.signedOffAt == nil })
    }

    func testCaptureNamesAreOnlyReadInsideSnagsOwnFolder() {
        XCTAssertEqual(JobSource.app(fromCapture: "/support/captures/x/Bin Man – 12.png", capturesFolder: captures), "Bin Man")
        XCTAssertEqual(JobSource.app(fromCapture: "/support/captures/x/A – B – 2.png", capturesFolder: captures), "A – B")
        XCTAssertNil(JobSource.app(fromCapture: "/elsewhere/Bin Man – 1.png", capturesFolder: captures))
        XCTAssertNil(JobSource.app(fromCapture: "/support/captures/x/steve.mn home desktop.png", capturesFolder: captures))
    }

    // MARK: Kept between launches

    private func scratch() throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("snag-jobs-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        return folder
    }

    func testAnEarlierWalkRoundIsSortedOnceAndItsFileKept() throws {
        let folder = try scratch()
        let legacy = WalkRoundStore(file: folder.appendingPathComponent("walk-round.json"))
        legacy.save(WalkRound(rooms: [
            room(folder.appendingPathComponent("captures/s/Bin Man – 1.png").path, snags: 2),
            room(folder.appendingPathComponent("captures/s/Marquee – 1.png"), snags: 1),
        ]))
        let store = JobStore(file: folder.appendingPathComponent("jobs.json"), legacy: legacy, capturesFolder: folder.appendingPathComponent("captures"))
        let first = store.restore(fileExists: { _ in true })
        XCTAssertTrue(first.sortedFromOneList)
        XCTAssertEqual(first.book.jobs.map(\.name), ["Bin Man", "Marquee"])
        XCTAssertFalse(FileManager.default.fileExists(atPath: legacy.file.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: folder.appendingPathComponent("walk-round before jobs.json").path))
        let second = store.restore(fileExists: { _ in true })
        XCTAssertFalse(second.sortedFromOneList)
        XCTAssertEqual(second.book, first.book)
    }

    private func room(_ url: URL, snags: Int) -> Room { room(url.path, snags: snags) }

    func testSavedJobsComeBackWithMissingScreensKeptAndHalfDoneOnesMarked() throws {
        let folder = try scratch()
        let store = JobStore(file: folder.appendingPathComponent("jobs.json"), legacy: WalkRoundStore(file: folder.appendingPathComponent("walk-round.json")))
        var book = JobBook()
        book.open(source: JobSource.app("A"), name: "A")
        book.open.round.rooms = [room("/here.png"), room("/gone.png"), room("/mid.png", state: .inspecting)]
        book.setProjectFolder("/code/a", for: book.openID)
        book.open(named: "B")
        store.save(book)
        let back = store.restore(fileExists: { $0 != "/gone.png" })
        XCTAssertEqual(back.missing, ["/gone.png"])
        XCTAssertEqual(back.book.openID, book.openID)
        let a = try XCTUnwrap(back.book.jobs.first { $0.name == "A" })
        XCTAssertEqual(a.projectFolder, "/code/a")
        // A screenshot that isn't there just now keeps its screen: it may be on a drive that isn't connected.
        XCTAssertEqual(a.round.rooms.map(\.imagePath), ["/here.png", "/gone.png", "/mid.png"])
        XCTAssertEqual(a.round.rooms.map(\.state), [.done, .done, .failed(WalkRoundStore.interrupted)])
    }

    func testAnUnreadableJobsFileIsMovedAsideAndOneBadJobDoesNotSinkTheRest() throws {
        let folder = try scratch()
        let file = folder.appendingPathComponent("jobs.json")
        let store = JobStore(file: file, legacy: WalkRoundStore(file: folder.appendingPathComponent("walk-round.json")))
        try Data("not json".utf8).write(to: file)
        let back = store.restore()
        XCTAssertNotNil(back.keptAside)
        XCTAssertTrue(back.book.open.isBlank)

        let good = Job(name: "Good")
        let json = #"{"openID":"\#(good.id.uuidString)","jobs":[17,{"id":"\#(good.id.uuidString)","name":"Good","round":{"startedAt":0,"rooms":[]}}]}"#
        let book = try JSONDecoder().decode(JobBook.self, from: Data(json.utf8))
        XCTAssertEqual(book.jobs.map(\.name), ["Good"])
    }

    // MARK: The job sheet says whose it is

    func testTheJobSheetNamesItsJob() {
        let round = WalkRound(rooms: [room("/a.png", snags: 1)])
        XCTAssertTrue(JobSheet.markdown(for: round, job: "Bin Man").hasPrefix("# Snag list: Bin Man\n"))
        XCTAssertTrue(JobSheet.markdown(for: round).hasPrefix("# Snag list\n"))
        XCTAssertTrue(Handoff.sheet(for: round, job: "Bin\nMan").hasPrefix("# Snag list: Bin Man\n"))
    }

    func testWebCapturesAreGroupedBySize() {
        func room(_ name: String) -> Room { Room(imagePath: "/tmp/\(name).png") }
        let rooms = [room("usedashbar.com – home – phone – 1"), room("usedashbar.com – home – desktop – dark – 2"),
                     room("Bin Man – 1"), room("usedashbar.com – home – phone – 2"), room("usedashbar.com – home – tablet (2)")]
        let groups = ScreenGroups(rooms)
        XCTAssertEqual(groups.loose.map(\.label), ["Bin Man – 1"])
        XCTAssertEqual(groups.sized.map(\.size), [.phone, .tablet, .desktop])
        XCTAssertEqual(groups.sized[0].rooms.count, 2)

        // One size only: nothing to tell apart, so no groups.
        let one = ScreenGroups([room("usedashbar.com – home – phone – 1"), room("usedashbar.com – home – phone – 2")])
        XCTAssertTrue(one.sized.isEmpty)
        XCTAssertEqual(one.loose.count, 2)
        XCTAssertNil(WebShot.size(fromLabel: "Bin Man – 1"))
    }

    func testCostEstimateReadsAsMoney() {
        XCTAssertEqual(WebShot.costEstimate(screens: 3), "about 18 cents")
        XCTAssertEqual(WebShot.costEstimate(screens: 24), "about $1.44")
    }

    func testCallsAreNamedAfterTheirScreen() {
        XCTAssertEqual(ClaudeCLI.sessionName("inspecting", imagePath: "/x/2026-12-06T11-13-37Z/Bin Man – 1.png"), "Snag: inspecting Bin Man – 1")
        XCTAssertEqual(ClaudeCLI.arguments(schema: "{}", name: "Snag: inspecting Bin Man – 1").suffix(2), ["--name", "Snag: inspecting Bin Man – 1"])
        XCTAssertFalse(ClaudeCLI.arguments(schema: "{}").contains("--name"))
    }

    func testCallsRunInAFolderNamedAfterTheJob() {
        let support = URL(fileURLWithPath: "/s")
        XCTAssertEqual(ClaudeCLI.workFolder(job: "usedashbar.com", in: support).path, "/s/work/usedashbar.com")
        XCTAssertEqual(ClaudeCLI.workFolder(job: "a/b: c", in: support).lastPathComponent, "a b  c")
        // No job, or a name that would be no folder at all: a plain one.
        for name in [nil, "", "..", " / "] {
            XCTAssertEqual(ClaudeCLI.workFolder(job: name, in: support).path, "/s/work/Snag")
        }
        // Only the screenshot's own folder is added to what the call may read.
        let args = ClaudeCLI.arguments(schema: "{}", alsoReadable: [URL(fileURLWithPath: "/shots/today")])
        XCTAssertEqual(args.suffix(2), ["--add-dir", "/shots/today"])
        XCTAssertFalse(ClaudeCLI.arguments(schema: "{}").contains("--add-dir"))
    }

    func testAWebCaptureRemembersWhereItCameFrom() throws {
        let origin = WebOrigin(url: "https://usedashbar.com/docs/install?tab=brew", size: .tablet, look: .light, slice: 3)
        // On the owner's machine: same path and query, their host, plain http.
        XCTAssertEqual(origin.address(onLocal: "localhost:3000")?.absoluteString, "http://localhost:3000/docs/install?tab=brew")
        XCTAssertEqual(WebOrigin(url: "https://usedashbar.com", size: .phone, look: .dark).address(onLocal: "localhost:4321/ignored")?.absoluteString,
                       "http://localhost:4321/")
        XCTAssertNil(origin.address(onLocal: "not an address"))

        // Kept on the screen through a save.
        let room = Room(imagePath: "/tmp/x.png", web: origin)
        XCTAssertEqual(try JSONDecoder().decode(Room.self, from: JSONEncoder().encode(room)).web, origin)

        // A capture from before origins were kept is read back from its label.
        XCTAssertEqual(Room(imagePath: "/c/usedashbar.com – home – phone – 3.png").webOrigin,
                       WebOrigin(url: "https://usedashbar.com/", size: .phone, look: .dark, slice: 3))
        XCTAssertEqual(WebOrigin(label: "usedashbar.com – docs install – desktop – light – 2 recheck-170"),
                       WebOrigin(url: "https://usedashbar.com/docs/install", size: .desktop, look: .light, slice: 2))
        XCTAssertEqual(WebOrigin(label: "usedashbar.com – home – tablet")?.slice, nil)
        XCTAssertNil(Room(imagePath: "/c/Bin Man – 1.png").webOrigin)
        XCTAssertNil(WebOrigin(label: "My notes – draft – phone"))

        // Screens of one load share a key; a different size doesn't.
        XCTAssertEqual(origin.pageKey, WebOrigin(url: origin.url, size: .tablet, look: .light, slice: 7).pageKey)
        XCTAssertNotEqual(origin.pageKey, WebOrigin(url: origin.url, size: .phone, look: .light, slice: 3).pageKey)

        var book = JobBook()
        book.open(source: JobSource.site("usedashbar.com"), name: "usedashbar.com")
        book.setLocalAddress("localhost:3000", for: book.openID)
        XCTAssertEqual(try JSONDecoder().decode(JobBook.self, from: JSONEncoder().encode(book)).open.localAddress, "localhost:3000")
    }

    func testALongNoteIsCutAtAWordWithAnEllipsis() {
        let long = Array(repeating: "padding", count: 120).joined(separator: " ")
        let cut = AgentServer.trimmed(long)
        XCTAssertTrue(cut.count <= AgentServer.noteLimit + 1)
        XCTAssertTrue(cut.hasSuffix("padding…"))
        XCTAssertEqual(AgentServer.trimmed("Short note."), "Short note.")
    }

    func testALookAgainThatStillSeesItWithdrawsTheAgentsWord() {
        let gone = Snag(title: "a", detail: "", severity: .minor, box: Box(x: 0, y: 0, w: 1, h: 1), claim: "fixed it")
        let stays = Snag(title: "b", detail: "", severity: .minor, box: Box(x: 0, y: 0, w: 1, h: 1), claim: "fixed it too")
        var room = Room(imagePath: "/tmp/x.png", snags: [gone, stays], state: .done)
        let asked = [gone.id, stays.id]
        XCTAssertEqual(room.apply(Recheck.Answer(sameScreen: true, stillThere: [2]), asked: asked), 1)
        XCTAssertEqual(room.withdrawClaims(among: asked), 1)
        XCTAssertEqual(room.snags[0].status, .fixed)
        XCTAssertEqual(room.snags[1].status, .open)
        XCTAssertNil(room.snags[1].claim)
        XCTAssertTrue(room.snags[1].isUntouched)
    }
}
