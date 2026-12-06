import XCTest
@testable import SnagCore

final class AgentRequestTests: XCTestCase {
    private var folder: URL!
    private var box: RequestBox!

    override func setUp() {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("snag-requests-\(UUID().uuidString)")
        box = RequestBox(folder: folder.appendingPathComponent("requests"))
    }

    override func tearDown() { try? FileManager.default.removeItem(at: folder) }

    private func snag(_ title: String, claim: String? = nil, status: SnagStatus = .open) -> Snag {
        var snag = Snag(title: title, detail: "d", severity: .minor, box: Box(x: 0, y: 0, w: 0.1, h: 0.1), status: status)
        snag.claim = claim
        return snag
    }

    private func book() -> JobBook {
        var book = JobBook()
        book.open(source: JobSource.site("usedashbar.com"), name: "usedashbar.com")
        book.setLocalAddress("localhost:4321", for: book.openID)
        book.open(source: JobSource.app("Bin Man"), name: "Bin Man")
        return book
    }

    // MARK: The folder

    func testARequestIsTakenOnceOldestFirst() throws {
        let first = AgentRequest(kind: .inspect, url: "localhost:3000", at: Date(timeIntervalSinceNow: -5))
        let second = AgentRequest(kind: .lookAgain, job: "Dashbar")
        try box.add(second)
        try box.add(first)
        XCTAssertEqual(box.drain().map(\.id), [first.id, second.id])
        XCTAssertEqual(box.drain(), [])
    }

    func testARequestNobodyIsWaitingForIsThrownAway() throws {
        try box.add(AgentRequest(kind: .inspect, url: "localhost:3000", at: Date(timeIntervalSinceNow: -600)))
        XCTAssertEqual(box.drain(), [])
        XCTAssertEqual(box.drain(), [], "and it isn't left to be found again")
    }

    func testAStatusIsReadUntilCleared() {
        let id = UUID()
        XCTAssertNil(box.status(for: id))
        box.report(AgentStatus(.working, "Capturing."), for: id)
        XCTAssertEqual(box.status(for: id), AgentStatus(.working, "Capturing."))
        box.report(AgentStatus(.done, "Two snags."), for: id)
        XCTAssertEqual(box.status(for: id)?.state, .done)
        box.clear(id)
        XCTAssertNil(box.status(for: id))
    }

    func testDrainingLeavesStatusesAlone() throws {
        let id = UUID()
        box.report(AgentStatus(.working, "Capturing."), for: id)
        XCTAssertEqual(box.drain(), [])
        XCTAssertNotNil(box.status(for: id))
    }

    // MARK: Which job

    func testALiveSiteFilesItselfByHost() {
        let book = book()
        let dashbar = book.jobs.first { $0.name == "usedashbar.com" }!.id
        XCTAssertEqual(AgentWork.target(url: URL(string: "https://usedashbar.com/docs")!, named: nil, in: book), .success(.job(dashbar)))
        XCTAssertEqual(AgentWork.target(url: URL(string: "https://steve.mn/")!, named: nil, in: book),
                       .success(.new(name: "steve.mn", source: "site:steve.mn")))
    }

    func testALocalAddressGoesToTheJobKnownToRunThere() {
        let book = book()
        let dashbar = book.jobs.first { $0.name == "usedashbar.com" }!.id
        XCTAssertEqual(AgentWork.target(url: URL(string: "http://localhost:4321/pricing")!, named: nil, in: book), .success(.job(dashbar)))
    }

    func testALocalAddressNoJobRunsAtNeedsAName() {
        let book = book()
        guard case .failure(let refusal) = AgentWork.target(url: URL(string: "http://localhost:3000/")!, named: nil, in: book) else {
            return XCTFail("should ask which job")
        }
        XCTAssertTrue(refusal.message.contains("localhost:3000"))
        XCTAssertTrue(refusal.message.contains("Bin Man"))
        // Named: an existing job by name, or a new one that isn't tied to "localhost" as its site.
        let binMan = book.jobs.first { $0.name == "Bin Man" }!.id
        XCTAssertEqual(AgentWork.target(url: URL(string: "http://localhost:3000/")!, named: "bin man", in: book), .success(.job(binMan)))
        XCTAssertEqual(AgentWork.target(url: URL(string: "http://localhost:3000/")!, named: "Caley", in: book),
                       .success(.new(name: "Caley", source: nil)))
    }

    func testAJobIsMadeWithoutOpeningIt() {
        var book = book()
        let open = book.openID
        let made = book.ensureJob(source: nil, name: "Caley")
        XCTAssertEqual(book.openID, open)
        XCTAssertEqual(book.job(made)?.name, "Caley")
        XCTAssertEqual(book.ensureJob(source: nil, name: "caley"), made, "the same job the second time")
        XCTAssertEqual(book.ensureJob(source: "site:usedashbar.com", name: "anything"), book.jobs.first { $0.name == "usedashbar.com" }!.id)
    }

    func testNewScreensTakeThePlaceOfEarlierCapturesOfThePage() {
        var book = book()
        let job = book.jobs.first { $0.name == "usedashbar.com" }!.id
        let old = Room(imagePath: "/a.png", state: .done), kept = Room(imagePath: "/b.png", state: .done)
        book.add([old, kept], to: job)
        let fresh = Room(imagePath: "/c.png")
        book.add([fresh], to: job, replacing: [old.id])
        XCTAssertEqual(book.job(job)?.round.rooms.map(\.imagePath), ["/b.png", "/c.png"])
        XCTAssertEqual(book.jobID(forRoom: fresh.id), job)
    }

    func testWhichJobToLookAgainAt() {
        var book = book()
        guard case .failure(let none) = AgentWork.jobToLookAgain(named: nil, in: book) else { return XCTFail() }
        XCTAssertTrue(none.message.contains("mark_fixed"))
        let job = book.jobs.first { $0.name == "usedashbar.com" }!.id
        book.add([Room(imagePath: "/a.png", snags: [snag("Gap", claim: "Fixed it")], state: .done)], to: job)
        guard case .success(let found) = AgentWork.jobToLookAgain(named: nil, in: book) else { return XCTFail() }
        XCTAssertEqual(found.id, job)
        guard case .failure(let unknown) = AgentWork.jobToLookAgain(named: "Caley", in: book) else { return XCTFail() }
        XCTAssertTrue(unknown.message.contains("No job called"))
    }

    // MARK: Limits and sizes

    func testAnAgentsScreensAreCountedAndStartAgainWhenAllowed() throws {
        var book = book()
        let job = book.openID
        book.noteAgentScreens(12, for: job)
        book.noteAgentScreens(-3, for: job)
        XCTAssertEqual(book.job(job)?.agentScreens, 12)
        let saved = try JSONDecoder().decode(JobBook.self, from: JSONEncoder().encode(book))
        XCTAssertEqual(saved.job(job)?.agentScreens, 12)
        book.allowAgentScreens(for: job)
        XCTAssertEqual(book.job(job)?.agentScreens, 0)
    }

    func testAJobSavedBeforeTheCountHasNone() throws {
        let job = try JSONDecoder().decode(Job.self, from: Data(#"{"id":"86ACA1A8-7744-417E-8F0A-3AE9E733D62A","name":"Aside"}"#.utf8))
        XCTAssertEqual(job.agentScreens, 0)
    }

    func testSizesArePhoneAndDesktopUnlessAsked() {
        XCTAssertEqual(AgentWork.sizes(nil), [.phone, .desktop])
        XCTAssertEqual(AgentWork.sizes(["nonsense"]), [.phone, .desktop])
        XCTAssertEqual(AgentWork.sizes(["Desktop", "tablet"]), [.tablet, .desktop])
    }

    func testTheSamePageOnTheLiveSiteAndTheOwnersMachine() {
        let home = WebOrigin(url: "https://usedashbar.com/", size: .phone, look: .dark, slice: 2)
        XCTAssertTrue(AgentWork.samePage(home, as: URL(string: "http://localhost:4321")!))
        XCTAssertTrue(AgentWork.samePage(home, as: URL(string: "http://localhost:4321/")!))
        XCTAssertFalse(AgentWork.samePage(home, as: URL(string: "http://localhost:4321/docs")!))
        let docs = WebOrigin(url: "https://usedashbar.com/docs/?tab=a", size: .phone, look: .dark)
        XCTAssertTrue(AgentWork.samePage(docs, as: URL(string: "http://localhost:4321/docs?tab=a")!))
        XCTAssertFalse(AgentWork.samePage(docs, as: URL(string: "http://localhost:4321/docs?tab=b")!))
    }

    // MARK: What the agent is told

    func testWhatAnInspectionFound() {
        let room = Room(imagePath: "/a.png", screen: "Phone, home", snags: [snag("Gap"), snag("Old", status: .fixed)], state: .done)
        let clean = Room(imagePath: "/b.png", screen: "Desktop, home", state: .done)
        let text = AgentWork.inspected([room, clean], job: "Dashbar", notes: ["3 more screens were left out."])
        XCTAssertTrue(text.contains("2 screens inspected, 1 snag found."))
        XCTAssertTrue(text.contains("[\(AgentServer.short(room.snags[0].id))] **Gap**"))
        XCTAssertFalse(text.contains("Old"))
        XCTAssertFalse(text.contains("Desktop, home"), "a clean screen has nothing to list")
        XCTAssertTrue(text.contains("Note: 3 more screens were left out."))
        XCTAssertTrue(text.contains("look_again"))
        XCTAssertTrue(AgentWork.inspected([clean], job: "Dashbar", notes: []).contains("Nothing to fix"))
    }

    func testWhatALookAgainFound() {
        let gone = snag("Gap", status: .fixed), left = snag("Clipped title")
        let room = Room(imagePath: "/a.png", screen: "Phone, home", snags: [gone, left], state: .done)
        let text = AgentWork.lookedAgain(job: "Dashbar", gone: [gone], still: [(room, [left])], unchecked: 0, notes: [])
        XCTAssertTrue(text.contains("1 snag is gone and ticked off. 1 is still there."))
        XCTAssertTrue(text.contains("## Still there"))
        XCTAssertTrue(text.contains("**Clipped title**"))
        let clean = AgentWork.lookedAgain(job: "Dashbar", gone: [gone], still: [(room, [])], unchecked: 0, notes: [])
        XCTAssertFalse(clean.contains("## Still there"))
        XCTAssertFalse(clean.contains("once more"))
    }

    // MARK: The server's side

    /// A server whose clock is the test's: every half-second "sleep" runs `tick` with the time waited.
    private func server(tick: @escaping (TimeInterval) -> Void = { _ in }, wake: @escaping () -> Void = {}) -> AgentServer {
        var server = AgentServer(version: "1.0", inbox: ClaimInbox(folder: folder.appendingPathComponent("inbox")), book: { JobBook() }, screenshot: { _ in nil })
        server.requests = box
        server.wake = wake
        var waited: TimeInterval = 0
        server.sleep = { seconds in
            waited += seconds
            tick(waited)
        }
        return server
    }

    private func call(_ server: AgentServer, _ tool: String, _ arguments: [String: Any]) -> (text: String, isError: Bool) {
        let line = AgentServer.encode(["jsonrpc": "2.0", "id": 1, "method": "tools/call", "params": ["name": tool, "arguments": arguments]])
        let reply = try! JSONSerialization.jsonObject(with: Data(server.handle(line: line)!.utf8)) as! [String: Any]
        let result = reply["result"] as! [String: Any]
        return ((result["content"] as! [[String: Any]])[0]["text"] as! String, result["isError"] as! Bool)
    }

    func testInspectingAPageWaitsForTheAppsAnswer() {
        let box = box!
        var taken: AgentRequest?
        let server = server(tick: { waited in
            // The app: takes the request, works, then answers.
            if taken == nil, let request = box.drain().first {
                taken = request
                box.report(AgentStatus(.working, "Capturing localhost:3000."), for: request.id)
            } else if waited >= 4, let taken {
                box.report(AgentStatus(.done, "2 screens inspected, 1 snag found."), for: taken.id)
            }
        })
        let reply = call(server, "inspect_page", ["url": "localhost:3000/pricing", "job": "Caley", "sizes": ["phone"]])
        XCTAssertEqual(reply.text, "2 screens inspected, 1 snag found.")
        XCTAssertFalse(reply.isError)
        XCTAssertEqual(taken?.kind, .inspect)
        XCTAssertEqual(taken?.url, "localhost:3000/pricing")
        XCTAssertEqual(taken?.job, "Caley")
        XCTAssertEqual(taken?.sizes, ["phone"])
        XCTAssertNil(box.status(for: taken!.id), "the answer is cleared away once passed on")
    }

    func testAnAddressThatIsntAWebPageIsRefusedBeforeAskingTheApp() {
        let reply = call(server(), "inspect_page", ["url": "file:///etc/passwd"])
        XCTAssertTrue(reply.isError)
        XCTAssertEqual(box.drain(), [])
    }

    func testSnagIsOpenedOnceWhenNothingTakesTheRequestAndTheRequestIsWithdrawn() {
        var woken = 0
        let reply = call(server(wake: { woken += 1 }), "look_again", ["job": "Dashbar"])
        XCTAssertTrue(reply.isError)
        XCTAssertTrue(reply.text.contains("isn't open"))
        XCTAssertEqual(woken, 1)
        XCTAssertEqual(box.drain(), [], "not left for the app to run later, when nobody is waiting")
    }

    func testAFailureComesBackAsAnError() {
        let box = box!
        let server = server(tick: { _ in
            if let request = box.drain().first { box.report(AgentStatus(.failed, "Say which job."), for: request.id) }
        })
        let reply = call(server, "look_again", [:])
        XCTAssertTrue(reply.isError)
        XCTAssertEqual(reply.text, "Say which job.")
    }

    func testALongInspectionHandsBackAnIdToWaitOn() {
        let box = box!
        var id: UUID?
        var finish = false
        let server = server(tick: { _ in
            if let request = box.drain().first {
                id = request.id
                box.report(AgentStatus(.working, "Inspected 3 of 16 screens."), for: request.id)
            }
            if finish, let id { box.report(AgentStatus(.done, "All done."), for: id) }
        })
        let first = call(server, "inspect_page", ["url": "https://usedashbar.com"])
        XCTAssertFalse(first.isError)
        XCTAssertTrue(first.text.contains("Inspected 3 of 16 screens."))
        XCTAssertTrue(first.text.contains(id!.uuidString))
        finish = true
        XCTAssertEqual(call(server, "wait_for_snag", ["request": id!.uuidString]).text, "All done.")
        XCTAssertTrue(call(server, "wait_for_snag", ["request": id!.uuidString]).isError, "collected already")
        XCTAssertTrue(call(server, "wait_for_snag", ["request": "nonsense"]).isError)
    }

    func testAWebJobsPromptHasTheAgentCheckItsOwnFixes() {
        XCTAssertFalse(AgentServer.prompt(job: "Bin Man").contains("look_again"))
        XCTAssertTrue(AgentServer.prompt(job: "Dashbar", web: true).contains("look_again"))
    }
}
