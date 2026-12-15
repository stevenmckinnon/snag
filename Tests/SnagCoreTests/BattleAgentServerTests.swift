import CoreGraphics
import ImageIO
import XCTest
@testable import SnagCore

/// The MCP server telling an agent the truth, and giving it what it needs to act first time.
final class BattleAgentServerTests: XCTestCase {
    private var folder: URL!

    override func setUp() {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("snag-battle-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDown() { try? FileManager.default.removeItem(at: folder) }

    // MARK: Helpers

    /// A PNG of this size: grey, with the given rectangle (pixels, from the top-left) red.
    @discardableResult
    private func png(_ name: String, width: Int, height: Int, red: CGRect? = nil) -> String {
        let space = CGColorSpace(name: CGColorSpace.sRGB)!
        let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.setFillColor(CGColor(srgbRed: 0.5, green: 0.5, blue: 0.5, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        if let red {
            context.setFillColor(CGColor(srgbRed: 1, green: 0, blue: 0, alpha: 1))
            context.fill(CGRect(x: red.minX, y: CGFloat(height) - red.maxY, width: red.width, height: red.height))
        }
        let url = folder.appendingPathComponent(name)
        let destination = CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil)!
        CGImageDestinationAddImage(destination, context.makeImage()!, nil)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        return url.path
    }

    private func id(_ text: String) -> UUID { UUID(uuidString: text)! }

    private func snag(_ title: String, _ id: UUID = UUID(), severity: Severity = .minor, box: Box = Box(x: 0.1, y: 0.2, w: 0.3, h: 0.05),
                      status: SnagStatus = .open, claim: String? = nil, query: String? = nil) -> Snag {
        Snag(id: id, title: title, detail: "Detail.", severity: severity, box: box, status: status, claim: claim, query: query)
    }

    private var inbox: ClaimInbox { ClaimInbox(folder: folder.appendingPathComponent("inbox", isDirectory: true)) }
    private var box: RequestBox { RequestBox(folder: folder.appendingPathComponent("requests", isDirectory: true)) }

    private func server(_ book: JobBook) -> AgentServer {
        var server = AgentServer(version: "1.0", inbox: inbox, book: { book }, screenshot: { _ in Data([1, 2, 3]) })
        server.requests = box
        server.sleep = { _ in }
        return server
    }

    private func call(_ server: AgentServer, _ tool: String, _ arguments: [String: Any] = [:]) -> (text: String, isError: Bool, images: [Data]) {
        let line = AgentServer.encode(["jsonrpc": "2.0", "id": 1, "method": "tools/call", "params": ["name": tool, "arguments": arguments]])
        let reply = try! JSONSerialization.jsonObject(with: Data(server.handle(line: line)!.utf8)) as! [String: Any]
        let result = reply["result"] as! [String: Any]
        let content = result["content"] as! [[String: Any]]
        let images = content.dropFirst().compactMap { ($0["data"] as? String).flatMap { Data(base64Encoded: $0) } }
        return (content[0]["text"] as! String, result["isError"] as! Bool, images)
    }

    private func job(_ name: String, _ rooms: [Room], houseRules: String? = nil) -> Job {
        var job = Job(name: name, round: WalkRound(rooms: rooms))
        job.houseRules = houseRules
        return job
    }

    // MARK: 1. A status left "working" by a Snag that stopped

    func testAStaleWorkingStatusAnswersAsStopped() throws {
        let box = box
        let request = UUID()
        box.report(AgentStatus(.working, "Inspected 3 of 16 screens."), for: request)
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -3 * 3600)],
                                              ofItemAtPath: box.folder.appendingPathComponent("\(request.uuidString).status.json").path)
        XCTAssertTrue(box.isStale(request))
        let reply = call(server(JobBook()), "wait_for_snag", ["request": request.uuidString])
        XCTAssertTrue(reply.isError)
        XCTAssertEqual(reply.text, "Snag stopped before finishing this. Ask again.")
        XCTAssertFalse(reply.text.contains("wait_for_snag"))
    }

    func testATouchedWorkingStatusIsNotStaleAndStillAnswersAsGoing() throws {
        let box = box
        let request = UUID()
        box.report(AgentStatus(.working, "Inspected 3 of 16 screens."), for: request)
        let file = box.folder.appendingPathComponent("\(request.uuidString).status.json").path
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -600)], ofItemAtPath: file)
        box.touch(request)
        XCTAssertFalse(box.isStale(request))
        XCTAssertEqual(box.status(for: request), AgentStatus(.working, "Inspected 3 of 16 screens."), "touching doesn't change what it says")
        var server = server(JobBook())
        server.waitLimit = 1
        let reply = call(server, "wait_for_snag", ["request": request.uuidString])
        XCTAssertFalse(reply.isError)
        XCTAssertTrue(reply.text.hasPrefix("Still going: Inspected 3 of 16 screens."))
        // A finished status is never stale, however old.
        box.report(AgentStatus(.done, "Done."), for: request)
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -3 * 3600)], ofItemAtPath: file)
        XCTAssertFalse(box.isStale(request))
    }

    func testFailWorkingMarksEveryWorkingStatusStoppedAndTheAgentHearsIt() {
        let box = box
        let working = UUID(), done = UUID()
        box.report(AgentStatus(.working, "Capturing."), for: working)
        box.report(AgentStatus(.done, "Two snags."), for: done)
        XCTAssertEqual(box.failWorking(), 1)
        XCTAssertEqual(box.status(for: working), AgentStatus(.failed, RequestBox.stopped))
        XCTAssertEqual(box.status(for: done), AgentStatus(.done, "Two snags."))
        XCTAssertEqual(box.failWorking(), 0)
        XCTAssertEqual(call(server(JobBook()), "wait_for_snag", ["request": working.uuidString]).text, RequestBox.stopped)
    }

    // MARK: 2. Unfinished screens are never reported clean

    func testARoundWithWaitingScreensNeverSaysTheyAreClean() {
        let waiting = Room(imagePath: "/x/a.png", state: .waiting)
        let busy = Room(imagePath: "/x/b.png", state: .inspecting)
        let text = AgentWork.inspected([waiting, busy], job: "Caley", notes: [])
        XCTAssertFalse(text.contains("Nothing to fix"))
        XCTAssertTrue(text.contains("0 screens inspected, 0 snags found."))
        XCTAssertTrue(text.contains("2 screens are still being inspected; call get_snags for this job in a minute."))

        let clean = Room(imagePath: "/x/c.png", screen: "Desktop, home", state: .done)
        let failed = Room(imagePath: "/x/d.png", screen: "Phone, home", state: .failed("The screenshot isn't there any more."))
        let mixed = AgentWork.inspected([clean, waiting, failed], job: "Caley", notes: [])
        XCTAssertTrue(mixed.contains("1 screen inspected, 0 snags found."))
        XCTAssertTrue(mixed.contains("1 screen is still being inspected"))
        XCTAssertTrue(mixed.contains("1 screen couldn't be inspected; the owner can retry it in Snag."))
        XCTAssertTrue(mixed.contains("- Failed: Phone, home (screen id \(AgentServer.short(failed.id))): The screenshot isn't there any more."))
        XCTAssertFalse(mixed.contains("Nothing to fix"))
        XCTAssertTrue(AgentWork.inspected([clean], job: "Caley", notes: []).contains("Nothing to fix"))
    }

    func testALookAgainAtAScreenNotFinishedDecidesNothing() {
        let left = snag("Clipped title")
        let busy = Room(imagePath: "/x/a.png", screen: "Phone, home", snags: [left], state: .inspecting)
        let text = AgentWork.lookedAgain(job: "Caley", gone: [], still: [(busy, [left])], unchecked: 0, notes: [])
        XCTAssertTrue(text.contains("Nothing was decided"))
        XCTAssertFalse(text.contains("## Still there"))
        XCTAssertTrue(text.contains("still being looked at"))

        let failed = Room(imagePath: "/x/b.png", screen: "Phone, about", snags: [left], state: .failed("Couldn't load the page."))
        let failedText = AgentWork.lookedAgain(job: "Caley", gone: [], still: [(failed, [left])], unchecked: 1, notes: [])
        XCTAssertTrue(failedText.contains("- Failed: Phone, about"))
        XCTAssertFalse(failedText.contains("## Still there"))
    }

    // MARK: 3. A jobs file that can't be read

    func testATruncatedJobsFileIsAnErrorNotNoJobs() throws {
        let file = folder.appendingPathComponent("jobs.json")
        let saved = try JSONEncoder().encode(JobBook(jobs: [job("Caley", [Room(imagePath: "/x/a.png", snags: [snag("Gap")], state: .done)])]))
        try saved.prefix(saved.count / 2).write(to: file)
        var server = AgentServer(version: "1.0", store: JobStore(file: file), inbox: inbox)
        server.requests = box
        for tool in ["list_jobs", "get_snags"] {
            let reply = call(server, tool)
            XCTAssertTrue(reply.isError, tool)
            XCTAssertTrue(reply.text.contains("saved jobs can't be read"), tool)
            XCTAssertTrue(reply.text.contains("Ask the owner to open Snag"), tool)
        }
        XCTAssertTrue(call(server, "mark_fixed", ["snags": ["aaaaaaaa"], "note": "n"]).isError)
        XCTAssertTrue(inbox.pending().isEmpty)

        // No file at all is the truth: no jobs yet.
        try FileManager.default.removeItem(at: file)
        let none = call(server, "list_jobs")
        XCTAssertFalse(none.isError)
        XCTAssertTrue(none.text.contains("no jobs yet"))
        // And a whole file reads.
        try saved.write(to: file)
        XCTAssertTrue(call(server, "list_jobs").text.contains("- Caley: 1 open snag"))
    }

    // MARK: 4. Ids

    func testShortIdsAreRefused() {
        let gap = snag("Gap", id("A1B2C3D4-0000-4000-8000-000000000001"))
        let room = Room(id: id("E5F6A7B8-0000-4000-8000-000000000002"), imagePath: "/x/a.png", snags: [gap], state: .done, simulator: "iPhone 16 Pro")
        let server = server(JobBook(jobs: [job("Caley", [room])]))
        for short in ["a", "a1b2c3d"] {
            let marked = call(server, "mark_fixed", ["snags": [short], "note": "Moved it."])
            XCTAssertTrue(marked.isError, short)
            XCTAssertTrue(marked.text.contains("too short"), short)
            XCTAssertTrue(call(server, "query_snag", ["snag": short, "reason": "r"]).isError, short)
            let screen = call(server, "get_screenshot", ["screen": short])
            XCTAssertTrue(screen.isError, short)
            XCTAssertTrue(screen.text.contains("at least the first 8 characters"), short)
            guard case .failure(let refusal) = AgentWork.screenToLookAgain(short, in: JobBook(jobs: [job("Caley", [room])])) else { return XCTFail() }
            XCTAssertTrue(refusal.message.contains("at least the first 8 characters"))
        }
        XCTAssertTrue(inbox.pending().isEmpty, "nothing reported on a guess")
        XCTAssertFalse(call(server, "mark_fixed", ["snags": ["a1b2c3d4"], "note": "Moved it."]).isError)
        XCTAssertEqual(inbox.pending().map(\.claim.snags), [[gap.id]])
        XCTAssertNoThrow(try AgentWork.screenToLookAgain("e5f6a7b8", in: JobBook(jobs: [job("Caley", [room])])).get())
    }

    func testIdsThatShareTheirFirstEightCharactersAreShownLonger() {
        let one = snag("Gap", id("A1111111-0000-4000-8000-000000000001"))
        let two = snag("Wraps", id("A1111111-1111-4000-8000-000000000002"))
        let three = snag("Clipped", id("B2222222-0000-4000-8000-000000000003"))
        let server = server(JobBook(jobs: [job("Caley", [Room(imagePath: "/x/a.png", snags: [one, two, three], state: .done)])]))
        let list = call(server, "get_snags", ["job": "Caley"]).text
        XCTAssertTrue(list.contains("- [a1111111-0] **Gap**"))
        XCTAssertTrue(list.contains("- [a1111111-1] **Wraps**"))
        XCTAssertTrue(list.contains("- [b2222222] **Clipped**"))
        let vague = call(server, "mark_fixed", ["snags": ["a1111111"], "note": "n"])
        XCTAssertTrue(vague.isError)
        XCTAssertTrue(vague.text.contains("matches more than one snag"))
        XCTAssertFalse(call(server, "mark_fixed", ["snags": ["a1111111-1"], "note": "n"]).isError)
        XCTAssertEqual(inbox.pending().map(\.claim.snags), [[two.id]])
        XCTAssertEqual(ShortID.of(three.id, among: [one.id, two.id, three.id]), "b2222222")
    }

    // MARK: 5 and 6. What the screen is of, and screens that can't be read

    func testAWebScreensLinesCarryItsAddressSizeAppearanceAndPixels() {
        let path = png("Caley – pricing – phone – light – 2.png", width: 780, height: 1688)
        let page = Room(imagePath: path, screen: "Phone, pricing", snags: [snag("Gap")], state: .done,
                        web: WebOrigin(url: "http://localhost:3000/pricing", size: .phone, look: .light, slice: 2))
        let top = Room(imagePath: png("top.png", width: 2880, height: 1800), snags: [snag("Wraps")], state: .done,
                       web: WebOrigin(url: "http://localhost:3000/", size: .desktop, look: .dark))
        let sim = Room(imagePath: png("iPhone 16 Pro.png", width: 1206, height: 2622), snags: [snag("Cut")], state: .done, simulator: "iPhone 16 Pro")
        let gone = Room(imagePath: folder.appendingPathComponent("gone.png").path, snags: [snag("Lost")], state: .done)
        let list = call(server(JobBook(jobs: [job("Caley", [page, top, sim, gone])])), "get_snags", ["job": "Caley"]).text
        XCTAssertTrue(list.contains("Page: http://localhost:3000/pricing, phone (390 x 844 viewport), light, screen 2 down the page. Image: 780 x 1688 pixels."))
        XCTAssertTrue(list.contains("Page: http://localhost:3000/, desktop (1440 x 900 viewport), dark, top of the page. Image: 2880 x 1800 pixels."))
        XCTAssertTrue(list.contains("Device: iPhone 16 Pro. Image: 1206 x 2622 pixels."))
        XCTAssertTrue(list.contains("Screenshot file: \(gone.imagePath) (screenshot gone)"))
        XCTAssertFalse(list.contains("Screenshot file: \(path) (screenshot gone)"))
        XCTAssertEqual(JobSheet.pixelSize(of: gone.imagePath).map { [$0.width, $0.height] }, nil, "a missing file is no size, not a crash")
        // The same line goes with what an inspection found.
        XCTAssertTrue(AgentWork.inspected([page], job: "Caley", notes: []).contains("light, screen 2 down the page. Image: 780 x 1688 pixels."))
    }

    func testGetSnagsMentionsScreensThatCouldntBeInspected() {
        let done = Room(imagePath: "/x/a.png", snags: [snag("Gap")], state: .done)
        let failed = Room(imagePath: "/x/b.png", screen: "Phone, about", state: .failed("Claude Code isn't signed in."))
        let waiting = Room(imagePath: "/x/c.png", state: .waiting)
        let server = server(JobBook(jobs: [job("Caley", [done, failed, waiting])]))
        let list = call(server, "get_snags", ["job": "Caley"]).text
        XCTAssertTrue(list.contains("1 screen couldn't be inspected; the owner can retry it in Snag."))
        XCTAssertTrue(list.contains("1 screen is still being inspected; call get_snags for this job in a minute."))
        // With nothing open, a failed screen still isn't passed off as clean.
        let quiet = call(self.server(JobBook(jobs: [job("Caley", [failed])])), "get_snags", ["job": "Caley"]).text
        XCTAssertTrue(quiet.contains("couldn't be inspected"))
        XCTAssertTrue(call(server, "list_jobs").text.contains("1 still being inspected, 1 couldn't be inspected"))
    }

    // MARK: 7. The same fault at several sizes

    func testTheSameFaultAtSeveralSizesIsListedOnceAndEachIdStillWorksAlone() {
        let phoneSnag = snag("Tab label cut off mid-word", id("A1111111-0000-4000-8000-000000000001"), severity: .minor, box: Box(x: 0.1, y: 0.2, w: 0.3, h: 0.05))
        let deskSnag = snag(" tab label CUT off mid-word ", id("B1111111-0000-4000-8000-000000000002"), severity: .major, box: Box(x: 0.5, y: 0.1, w: 0.2, h: 0.04))
        let claimed = snag("Tab label cut off mid-word", id("C1111111-0000-4000-8000-000000000003"), claim: "Fixed the tab.")
        let otherPage = snag("Tab label cut off mid-word", id("D1111111-0000-4000-8000-000000000004"))
        let phone = Room(imagePath: "/x/p.png", screen: "Phone, pricing", snags: [phoneSnag], state: .done,
                         web: WebOrigin(url: "http://localhost:3000/pricing", size: .phone, look: .dark, slice: 1))
        let desktop = Room(imagePath: "/x/d.png", screen: "Desktop, pricing", snags: [deskSnag], state: .done,
                           web: WebOrigin(url: "http://localhost:3000/pricing", size: .desktop, look: .dark, slice: 1))
        let tablet = Room(imagePath: "/x/t.png", screen: "Tablet, pricing", snags: [claimed], state: .done,
                          web: WebOrigin(url: "http://localhost:3000/pricing", size: .tablet, look: .dark, slice: 1))
        let about = Room(imagePath: "/x/a.png", screen: "Phone, about", snags: [otherPage], state: .done,
                         web: WebOrigin(url: "http://localhost:3000/about", size: .phone, look: .dark, slice: 1))
        let book = JobBook(jobs: [job("Caley", [phone, desktop, tablet, about])])
        let server = server(book)
        let list = call(server, "get_snags", ["job": "Caley"]).text
        XCTAssertTrue(list.contains("- [a1111111, b1111111] **Tab label cut off mid-word** (major), seen on phone and desktop. Detail. Regions: phone x 10%, y 20%, 30% wide, 5% tall; desktop x 50%, y 10%, 20% wide, 4% tall."), list)
        XCTAssertTrue(list.contains("- [b1111111] Same as [a1111111] above."))
        XCTAssertTrue(list.contains("- [d1111111] **Tab label cut off mid-word** (minor)."), "another page's is its own")
        XCTAssertTrue(list.contains("## Already reported fixed"))
        XCTAssertFalse(list.contains("c1111111,"), "a reported fix isn't grouped with to-do ones")

        XCTAssertFalse(call(server, "mark_fixed", ["snags": "b1111111", "note": "Wider tab on desktop."]).isError)
        XCTAssertEqual(inbox.pending().map(\.claim.snags), [[deskSnag.id]], "one id marks one snag")
        XCTAssertTrue(call(server, "get_snags", ["job": "Caley"]).text.contains("- [a1111111] **Tab label cut off mid-word** (minor)."))
        XCTAssertEqual(book.jobs[0].round.rooms[1].snags[0].title, " tab label CUT off mid-word ", "nothing stored changes")
    }

    // MARK: 8. A snag close up

    func testGetScreenshotWithASnagReturnsTheScreenOutlinedAndTheBoxCloseUp() throws {
        let path = png("p.png", width: 1000, height: 2000, red: CGRect(x: 200, y: 400, width: 300, height: 100))
        let gap = snag("Gap", id("A1111111-0000-4000-8000-000000000001"), box: Box(x: 0.2, y: 0.2, w: 0.3, h: 0.05))
        let room = Room(id: id("E1111111-0000-4000-8000-000000000002"), imagePath: path, screen: "Phone, home", snags: [gap], state: .done)
        let server = server(JobBook(jobs: [job("Caley", [room])]))

        let reply = call(server, "get_screenshot", ["snag": "a1111111"])
        XCTAssertFalse(reply.isError, reply.text)
        XCTAssertEqual(reply.images.count, 2)
        func size(_ data: Data) -> (Int, Int) {
            let image = CGImageSourceCreateImageAtIndex(CGImageSourceCreateWithData(data as CFData, nil)!, 0, nil)!
            return (image.width, image.height)
        }
        let outlined = size(reply.images[0]), crop = size(reply.images[1])
        XCTAssertEqual(outlined.1, AgentServer.screenshotEdge)
        XCTAssertEqual(outlined.0, 784)
        // 300 x 100 pixels with 15% margin (at least 12) each side: 390 x 130, at full resolution.
        XCTAssertEqual(crop.0, 390)
        XCTAssertEqual(crop.1, 130)
        // The crop is of the box: its middle is the red rectangle.
        let image = CGImageSourceCreateImageAtIndex(CGImageSourceCreateWithData(reply.images[1] as CFData, nil)!, 0, nil)!
        let space = CGColorSpace(name: CGColorSpace.sRGB)!
        var pixel = [UInt8](repeating: 0, count: 4)
        let context = CGContext(data: &pixel, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4, space: space,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.draw(image, in: CGRect(x: -195, y: -65, width: 390, height: 130))
        XCTAssertGreaterThan(pixel[0], 200)
        XCTAssertLessThan(pixel[1], 60)
        XCTAssertTrue(reply.text.contains("outlined and numbered 1"))

        // Without snag, as before: one image.
        XCTAssertEqual(call(server, "get_screenshot", ["screen": "e1111111"]).images.count, 1)
        // A snag's id given as the screen finds its screen.
        let mixed = call(server, "get_screenshot", ["screen": "a1111111"])
        XCTAssertFalse(mixed.isError)
        XCTAssertEqual(mixed.images.count, 1)
        XCTAssertTrue(mixed.text.contains("is a snag's id; this is its screen"))
        // A file that has gone is said to have gone.
        try FileManager.default.removeItem(atPath: path)
        XCTAssertTrue(call(server, "get_screenshot", ["snag": "a1111111"]).text.contains("can't be read any more"))
    }

    // MARK: 9. Forgiving arguments, precise refusals

    func testIdsMayComeAsAStringOrAList() {
        let one = snag("Gap", id("A1111111-0000-4000-8000-000000000001"))
        let two = snag("Wraps", id("B1111111-0000-4000-8000-000000000002"))
        let server = server(JobBook(jobs: [job("Caley", [Room(imagePath: "/x/a.png", snags: [one, two], state: .done)])]))
        XCTAssertFalse(call(server, "mark_fixed", ["snags": "[a1111111]", "note": "Moved it."]).isError)
        XCTAssertFalse(call(server, "query_snag", ["snag": ["b1111111"], "reason": "Deliberate, see tokens.ts."]).isError)
        let claims = inbox.pending().map(\.claim)
        XCTAssertEqual(Set(claims.map(\.snags)), [[one.id], [two.id]])
        XCTAssertEqual(AgentServer.ids("a1111111, b1111111"), ["a1111111", "b1111111"])
    }

    func testAnIdTheOwnerHasClosedIsNamedAsSuch() {
        let fixed = snag("Gap", id("A1111111-0000-4000-8000-000000000001"), status: .fixed)
        let dismissed = snag("Wraps", id("B1111111-0000-4000-8000-000000000002"), status: .notASnag)
        let open = snag("Clipped", id("C1111111-0000-4000-8000-000000000003"))
        let server = server(JobBook(jobs: [job("Caley", [Room(imagePath: "/x/a.png", snags: [fixed, dismissed, open], state: .done)])]))
        let marked = call(server, "mark_fixed", ["snags": ["a1111111"], "note": "Moved it."])
        XCTAssertTrue(marked.isError)
        XCTAssertTrue(marked.text.contains("a1111111 is already fixed: the owner closed it"))
        XCTAssertFalse(marked.text.contains("Not found"))
        let queried = call(server, "query_snag", ["snag": "b1111111", "reason": "r"])
        XCTAssertTrue(queried.text.contains("b1111111 was dismissed by the owner as not a snag"))
        let mixed = call(server, "mark_fixed", ["snags": ["c1111111", "a1111111", "ffffffff"], "note": "Moved it."])
        XCTAssertFalse(mixed.isError)
        XCTAssertTrue(mixed.text.contains("Reported 1 fixed: Clipped"))
        XCTAssertTrue(mixed.text.contains("a1111111 is already fixed"))
        XCTAssertTrue(mixed.text.contains("Not found, so not reported: ffffffff"))
    }

    func testAnEmptySecondNoteKeepsTheFirst() {
        let gap = snag("Gap", id("A1111111-0000-4000-8000-000000000001"))
        let wraps = snag("Wraps", id("B1111111-0000-4000-8000-000000000002"))
        var book = JobBook(jobs: [job("Caley", [Room(imagePath: "/x/a.png", snags: [gap, wraps], state: .done)])])
        let server = server(book)
        // A first report needs a note.
        let bare = call(server, "mark_fixed", ["snags": ["a1111111"]])
        XCTAssertTrue(bare.isError)
        XCTAssertTrue(bare.text.contains("Give a note"))
        XCTAssertTrue(inbox.pending().isEmpty)

        XCTAssertFalse(call(server, "mark_fixed", ["snags": ["a1111111"], "note": "Centred it in Header.swift."]).isError)
        let again = call(server, "mark_fixed", ["snags": ["a1111111", "b1111111"], "note": "  "])
        XCTAssertFalse(again.isError)
        XCTAssertTrue(again.text.contains("earlier note is kept: Gap (Centred it in Header.swift.)"))
        XCTAssertTrue(again.text.contains("a note is needed the first time: b1111111"))
        let claims = inbox.drain()
        XCTAssertEqual(claims.count, 1, "nothing written that could blank the note")
        for claim in claims { book.take(claim) }
        XCTAssertEqual(book.jobs[0].round.rooms[0].snags[0].claim, "Centred it in Header.swift.")
        XCTAssertNil(book.jobs[0].round.rooms[0].snags[1].claim)
    }

    // MARK: 10. Whole page and appearance

    func testInspectPutsWholePageAndAppearanceInTheRequestForTheApp() {
        let box = box
        var taken: AgentRequest?
        var server = server(JobBook())
        server.sleep = { _ in
            if taken == nil, let request = box.drain().first {
                taken = request
                box.report(AgentStatus(.done, "Done."), for: request.id)
            }
        }
        XCTAssertEqual(call(server, "inspect_page", ["url": "localhost:3000", "job": "Caley", "whole_page": false, "appearance": "Both"]).text, "Done.")
        XCTAssertEqual(taken?.wholePage, false)
        XCTAssertEqual(taken?.appearance, "both")
        XCTAssertEqual(taken?.look, .both)

        taken = nil
        XCTAssertEqual(call(server, "inspect_page", ["url": "localhost:3000", "job": "Caley"]).text, "Done.")
        XCTAssertNil(taken?.wholePage, "left for the app's default")
        XCTAssertNil(taken?.appearance)

        let bad = call(server, "inspect_page", ["url": "localhost:3000", "appearance": "sepia"])
        XCTAssertTrue(bad.isError)
        XCTAssertTrue(bad.text.contains("light, dark or both"))
        XCTAssertTrue(call(server, "inspect_page", ["url": "localhost:3000", "whole_page": "yes"]).isError)

        // A request written before these existed still reads, and one written now reads in an older shape.
        let old = #"{"id":"86ACA1A8-7744-417E-8F0A-3AE9E733D62A","kind":"inspect","url":"localhost:3000","at":0}"#
        let decoded = try? JSONDecoder().decode(AgentRequest.self, from: Data(old.utf8))
        XCTAssertNotNil(decoded)
        XCTAssertNil(decoded?.wholePage)
    }

    // MARK: 11. Signed off

    func testListJobsSaysASignedOffJobIsSignedOff() {
        var done = job("Bin Man", [Room(imagePath: "/x/a.png", state: .done)])
        let signed = Date()
        done.round.signedOffAt = signed
        let list = call(server(JobBook(jobs: [done, job("Caley", [Room(imagePath: "/x/b.png", snags: [snag("Gap")], state: .done)])])), "list_jobs").text
        XCTAssertTrue(list.contains("- Bin Man: 0 open snags on 1 screen, signed off by the owner on \(SignOff.day(signed)). Project folder: not chosen."))
        XCTAssertFalse(list.contains("- Caley: 1 open snag on 1 screen, signed off"))
    }

    // MARK: 12. The job sheet for an agent that isn't connected

    func testTheJobSheetCarriesHouseRulesIdsAndWhatEachScreenIs() {
        let path = png("p.png", width: 780, height: 1688)
        let gap = snag("Gap", id("A1111111-0000-4000-8000-000000000001"))
        let room = Room(imagePath: path, screen: "Phone, pricing", snags: [gap], state: .done,
                        web: WebOrigin(url: "http://localhost:3000/pricing", size: .phone, look: .light, slice: 1))
        let caley = job("Caley", [room], houseRules: "- The hero overlaps the nav on purpose.")
        let sheet = JobSheet.markdown(for: caley)
        XCTAssertTrue(sheet.hasPrefix("# Snag list: Caley\n"))
        XCTAssertTrue(sheet.contains("The owner says these are deliberate; don't change them:\n- The hero overlaps the nav on purpose."))
        XCTAssertTrue(sheet.contains("Page: http://localhost:3000/pricing, phone (390 x 844 viewport), light, screen 1 down the page. Image: 780 x 1688 pixels."))
        XCTAssertTrue(sheet.contains("1. **Gap** (minor). Detail. Region: x 10%, y 20%, 30% wide, 5% tall. Id a1111111."))
        XCTAssertTrue(sheet.hasSuffix("List which you fixed and which you left, with the reason."))
        XCTAssertFalse(sheet.contains("re-take"))
        // The old call, with no job, still works, with no house rules block.
        XCTAssertFalse(JobSheet.markdown(for: caley.round, job: "Caley").contains("House rules"))
        XCTAssertTrue(Handoff.sheet(for: caley.round, job: "Caley").contains("Id a1111111."))
    }

    // MARK: 13. Annotations

    func testToolsSayWhatTheyDo() {
        let line = AgentServer.encode(["jsonrpc": "2.0", "id": 1, "method": "tools/list"])
        let reply = try! JSONSerialization.jsonObject(with: Data(server(JobBook()).handle(line: line)!.utf8)) as! [String: Any]
        let tools = (reply["result"] as! [String: Any])["tools"] as! [[String: Any]]
        func hints(_ name: String) -> [String: Bool] {
            (tools.first { $0["name"] as? String == name }?["annotations"] as? [String: Bool]) ?? [:]
        }
        for name in ["list_jobs", "get_snags", "get_screenshot", "wait_for_snag"] { XCTAssertEqual(hints(name), ["readOnlyHint": true], name) }
        for name in ["mark_fixed", "query_snag"] { XCTAssertEqual(hints(name), ["destructiveHint": false, "idempotentHint": true], name) }
        for name in ["inspect_page", "inspect_simulator", "look_again"] { XCTAssertEqual(hints(name), ["openWorldHint": true], name) }
        let page = tools.first { $0["name"] as? String == "inspect_page" }!
        let properties = (page["inputSchema"] as! [String: Any])["properties"] as! [String: Any]
        XCTAssertNotNil(properties["whole_page"])
        XCTAssertNotNil(properties["appearance"])
        XCTAssertFalse((page["description"] as! String).contains("\u{2014}"), "no em-dashes")
    }

    // MARK: 14. An inbox file that can't be read

    func testAnUnreadableInboxFileIsMovedAsideNotReadForEver() throws {
        let inbox = inbox
        try inbox.add(Claim(snags: [UUID()], note: "Moved it."))
        try Data("{\"snags\": [tru".utf8).write(to: inbox.folder.appendingPathComponent("broken.json"))
        XCTAssertEqual(inbox.drain().count, 1)
        XCTAssertTrue(FileManager.default.fileExists(atPath: inbox.unreadable.appendingPathComponent("broken.json").path))
        let left = try FileManager.default.contentsOfDirectory(atPath: inbox.folder.path).filter { $0.hasSuffix(".json") }
        XCTAssertEqual(left, [])
        XCTAssertEqual(inbox.drain().count, 0)
    }

    // MARK: The guards

    func testNoToolCanDismissRuleOrSetHouseRules() throws {
        let gap = snag("Gap", id("A1111111-0000-4000-8000-000000000001"))
        var book = JobBook(jobs: [job("Caley", [Room(imagePath: "/x/a.png", snags: [gap], state: .done)], houseRules: "Mine.")])
        let server = server(book)
        let line = AgentServer.encode(["jsonrpc": "2.0", "id": 1, "method": "tools/list"])
        let reply = try JSONSerialization.jsonObject(with: Data(server.handle(line: line)!.utf8)) as! [String: Any]
        let names = ((reply["result"] as! [String: Any])["tools"] as! [[String: Any]]).map { $0["name"] as! String }
        XCTAssertEqual(names, ["list_jobs", "get_snags", "get_screenshot", "mark_fixed", "query_snag", "inspect_page", "inspect_simulator", "look_again", "wait_for_snag"])
        // Whatever an agent passes, what reaches the app is a report or a query, and the snag stays open.
        _ = call(server, "mark_fixed", ["snags": ["a1111111"], "note": "n", "status": "notASnag", "dismiss": true, "houseRules": "x"])
        _ = call(server, "query_snag", ["snag": "a1111111", "reason": "r", "status": "notASnag", "dismiss": true])
        for claim in inbox.drain() {
            XCTAssertTrue([.fixed, .query].contains(claim.kind))
            book.take(claim)
        }
        XCTAssertEqual(book.jobs[0].round.rooms[0].snags[0].status, .open)
        XCTAssertEqual(book.jobs[0].houseRules, "Mine.")
    }

    func testNoToolWritesOutsideTheInboxAndRequestsFolders() throws {
        let file = folder.appendingPathComponent("jobs.json")
        let path = png("p.png", width: 100, height: 200)
        let gap = snag("Gap", id("A1111111-0000-4000-8000-000000000001"))
        let room = Room(id: id("E1111111-0000-4000-8000-000000000002"), imagePath: path, snags: [gap], state: .done)
        JobStore(file: file).save(JobBook(jobs: [job("Caley", [room])]))
        func everything() -> [String: Data] {
            var found: [String: Data] = [:]
            for case let url as URL in FileManager.default.enumerator(at: folder, includingPropertiesForKeys: nil)! {
                let rel = String(url.resolvingSymlinksInPath().path.dropFirst(folder.resolvingSymlinksInPath().path.count))
                if let data = try? Data(contentsOf: url) { found[rel] = data }
            }
            return found
        }
        let before = everything()
        var server = AgentServer(version: "1.0", store: JobStore(file: file), inbox: inbox)
        server.requests = box
        server.sleep = { _ in }
        server.startLimit = 1
        server.waitLimit = 2
        for (tool, arguments) in [
            ("list_jobs", [:]), ("get_snags", ["job": "Caley"]), ("get_screenshot", ["screen": "e1111111"]),
            ("get_screenshot", ["snag": "a1111111"]), ("mark_fixed", ["snags": ["a1111111"], "note": "n"]),
            ("query_snag", ["snag": "a1111111", "reason": "r"]), ("wait_for_snag", ["request": UUID().uuidString]),
            ("inspect_page", ["url": "localhost:3000", "job": "Caley"]), ("look_again", ["job": "Caley"]),
        ] as [(String, [String: Any])] {
            _ = call(server, tool, arguments)
        }
        for (name, data) in everything() where before[name] != data {
            XCTAssertTrue(name.hasPrefix("/inbox/") || name.hasPrefix("/requests/"), "\(name) was written")
        }
        XCTAssertEqual(try Data(contentsOf: file), before["/jobs.json"], "the saved jobs are only read")
    }
}
