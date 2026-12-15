import XCTest
import ImageIO
@testable import SnagCore

/// The owner's own work on a job: a snag they raise, a report they export, and their sign-off.
final class BattleOwnerTests: XCTestCase {
    private var folder: URL!

    override func setUp() {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("snag-owner-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDown() { try? FileManager.default.removeItem(at: folder) }

    // MARK: Helpers

    private func his(_ title: String, _ status: SnagStatus = .open, severity: Severity = .minor) -> Snag {
        Snag(title: title, detail: "He saw it.", severity: severity, box: Box(x: 0.1, y: 0.2, w: 0.3, h: 0.1), status: status)
    }

    private func owners(_ title: String = "Badge overlaps avatar", detail: String = "Bottom right of the avatar.") -> Snag {
        OwnerSnag.make(title: title, detail: detail, severity: .major, at: (x: 0.8, y: 0.3))!
    }

    private func reply(_ titles: [String]) -> ClaudeCLI.Reply {
        let snags = titles.map { "{\"title\":\"\($0)\",\"detail\":\"d\",\"severity\":\"minor\",\"box\":{\"x\":0.1,\"y\":0.1,\"w\":0.2,\"h\":0.2}}" }
        let json = "{\"screen\":\"iPhone, home\",\"snags\":[\(snags.joined(separator: ","))]}"
        return try! JSONDecoder().decode(ClaudeCLI.Reply.self, from: Data(json.utf8))
    }

    private func server(_ book: JobBook) -> AgentServer {
        AgentServer(version: "1.0", inbox: ClaimInbox(folder: folder.appendingPathComponent("inbox")), book: { book }, screenshot: { _ in Data([1]) })
    }

    private func call(_ server: AgentServer, _ tool: String, _ arguments: [String: Any] = [:]) -> String {
        let line = AgentServer.encode(["jsonrpc": "2.0", "id": 1, "method": "tools/call", "params": ["name": tool, "arguments": arguments]])
        let reply = try! JSONSerialization.jsonObject(with: Data(server.handle(line: line)!.utf8)) as! [String: Any]
        let content = (reply["result"] as! [String: Any])["content"] as! [[String: Any]]
        return content[0]["text"] as! String
    }

    /// A screenshot drawn here: a light page with a dark bar, `width` by `height`.
    private func screenshot(_ name: String, width: Int = 390, height: Int = 844, orientation: Int? = nil, type: String = "public.png") -> String {
        let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.setFillColor(CGColor(red: 0.96, green: 0.95, blue: 0.93, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.setFillColor(CGColor(red: 0.2, green: 0.3, blue: 0.6, alpha: 1))
        context.fill(CGRect(x: 0, y: height - height / 8, width: width, height: height / 8))
        context.setFillColor(CGColor(red: 0.85, green: 0.3, blue: 0.2, alpha: 1))
        context.fill(CGRect(x: width * 6 / 10, y: height / 2, width: width / 4, height: height / 12))
        let file = folder.appendingPathComponent(name)
        let output = CGImageDestinationCreateWithURL(file as CFURL, type as CFString, 1, nil)!
        let properties: [CFString: Any] = orientation.map { [kCGImagePropertyOrientation: $0] } ?? [:]
        CGImageDestinationAddImage(output, context.makeImage()!, properties as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(output))
        return file.path
    }

    // MARK: A snag the owner raises

    func testAnOwnersSnagIsMadeFromWhatTheyTyped() {
        XCTAssertNil(OwnerSnag.make(title: "  \n ", severity: .minor), "no title, no snag")
        let pointed = OwnerSnag.make(title: "Two\nlines", detail: "  Detail.  ", severity: .minor, at: (x: 0.5, y: 0.5))!
        XCTAssertTrue(pointed.raisedByOwner)
        XCTAssertEqual(pointed.status, .open)
        XCTAssertEqual(pointed.title, "Two lines")
        XCTAssertEqual(pointed.detail, "Detail.")
        XCTAssertEqual(pointed.box.centre.x, 0.5, accuracy: 0.0001)
        XCTAssertEqual(pointed.box.centre.y, 0.5, accuracy: 0.0001)
        // A point in a corner still makes a box on the picture.
        let corner = OwnerSnag.make(title: "Corner", severity: .minor, at: (x: 1, y: 0))!.box
        XCTAssertEqual(corner, corner.clamped)
        XCTAssertGreaterThan(corner.w, 0)
        // No point: the whole screen.
        let anywhere = OwnerSnag.make(title: "Feels slow", severity: .minor)!
        XCTAssertTrue(anywhere.box.isWhole)
        XCTAssertEqual(OwnerSnag.make(title: String(repeating: "a", count: 500), severity: .minor)!.title.count, OwnerSnag.titleLimit)
    }

    func testAnOwnersSnagRoundTripsAndAnOlderFileStillLoads() throws {
        var book = JobBook(jobs: [Job(name: "Bin Man", round: WalkRound(rooms: [Room(imagePath: "/a.png", snags: [his("Gap"), owners()], state: .done)]))])
        book.open(book.jobs[0].id)
        let data = try JSONEncoder().encode(book)
        let back = try JSONDecoder().decode(JobBook.self, from: data)
        let snags = back.jobs[0].round.rooms[0].snags
        XCTAssertEqual(snags.map(\.raisedByOwner), [false, true])
        XCTAssertEqual(back, book)
        // His snags are written as they always were.
        let hisJSON = String(decoding: try JSONEncoder().encode(his("Gap")), as: UTF8.self)
        XCTAssertFalse(hisJSON.contains("raisedByOwner"))
        // A file from before the field: every snag is his.
        let old = #"{"jobs":[{"id":"6C1A2B1E-4F7B-4E4B-9C8D-111111111111","name":"Old","round":{"startedAt":0,"rooms":[{"imagePath":"/a.png","state":{"done":{}},"snags":[{"title":"Gap","detail":"","severity":"minor","box":{"x":0,"y":0,"w":0.1,"h":0.1},"status":"open"}]}],"signedOffAt":10}}]}"#
        let report = LoadReport()
        let loaded = try report.decoder().decode(JobBook.self, from: Data(old.utf8))
        XCTAssertFalse(report.lostAnything)
        XCTAssertEqual(loaded.jobs[0].round.rooms[0].snags.first?.raisedByOwner, false)
        // A bad value is noted and read as his, not lost.
        let bad = old.replacingOccurrences(of: #""status":"open""#, with: #""status":"open","raisedByOwner":"yes""#)
        let badReport = LoadReport()
        let badLoaded = try badReport.decoder().decode(JobBook.self, from: Data(bad.utf8))
        XCTAssertEqual(badLoaded.jobs[0].round.rooms[0].snags.count, 1)
        XCTAssertTrue(badReport.lostAnything)
    }

    func testAnOwnersSnagIsOpenCountedAndListedAsTheirs() {
        let snag = owners("Badge <overlaps> avatar", detail: "")
        var round = WalkRound(rooms: [Room(imagePath: "/a.png", screen: "iPhone, profile", snags: [his("Gap", severity: .major)], state: .done)])
        XCTAssertTrue(round.raise(snag, on: round.rooms[0].id))
        XCTAssertFalse(round.raise(snag, on: round.rooms[0].id), "not twice")
        XCTAssertFalse(round.raise(his("Not the owner's"), on: round.rooms[0].id), "only an owner's snag is raised this way")
        XCTAssertEqual(round.openCount, 2)

        let markdown = JobSheet.markdown(for: round, job: "Bin Man")
        XCTAssertTrue(markdown.contains("2. **Badge <overlaps> avatar** (major, raised by the owner). Region:"), markdown)
        XCTAssertTrue(markdown.contains("1. **Gap** (major). He saw it."))

        var book = JobBook(jobs: [Job(name: "Bin Man", round: round)])
        book.open(book.jobs[0].id)
        let told = call(server(book), "get_snags", ["job": "Bin Man"])
        XCTAssertTrue(told.contains("**Badge <overlaps> avatar** (major, raised by the owner). Region:"), told)
        XCTAssertFalse(told.contains("**Gap** (major, raised"))
        XCTAssertTrue(call(server(book), "list_jobs").contains("2 open snags"))

        // Raised with no point: the agent is told it is about the whole screen.
        var whole = round
        whole.raise(OwnerSnag.make(title: "Everything is blurry", severity: .minor)!, on: whole.rooms[0].id)
        XCTAssertTrue(JobSheet.markdown(for: whole).contains("**Everything is blurry** (minor, raised by the owner). Region: the whole screen."))
    }

    func testAnAgentCanReportAnOwnersSnagFixedButNotRaiseOneOrSignOff() throws {
        let snag = owners()
        var book = JobBook(jobs: [Job(name: "Bin Man", round: WalkRound(rooms: [Room(imagePath: "/a.png", snags: [snag], state: .done)]))])
        XCTAssertEqual(book.take(Claim(snags: [snag.id], note: "Moved the badge.")), 1)
        let after = book.jobs[0].round.rooms[0].snags[0]
        XCTAssertTrue(after.isClaimed)
        XCTAssertTrue(after.raisedByOwner, "an agent's word doesn't change whose it is")
        XCTAssertEqual(after.status, .open, "only the owner closes it")

        // No tool lets an agent raise a snag or sign a job off.
        let line = AgentServer.encode(["jsonrpc": "2.0", "id": 1, "method": "tools/list", "params": [:]])
        let reply = try JSONSerialization.jsonObject(with: Data(server(book).handle(line: line)!.utf8)) as! [String: Any]
        let names = ((reply["result"] as! [String: Any])["tools"] as! [[String: Any]]).map { $0["name"] as! String }
        XCTAssertEqual(Set(names), ["list_jobs", "get_snags", "get_screenshot", "mark_fixed", "query_snag", "inspect_page",
                                    "inspect_simulator", "look_again", "wait_for_snag"])
    }

    func testAFreshInspectionKeepsTheOwnersSnags() {
        let snag = owners()
        var room = Room(imagePath: "/a.png", snags: [his("Old one"), snag], state: .done)
        room.clearForFreshInspection()
        XCTAssertEqual(room.snags, [snag], "his go, the owner's stay")
        room.state = .inspecting
        room.takeKeepingOwnerSnags(reply(["New one", "Another"]))
        XCTAssertEqual(room.snags.map(\.title), ["New one", "Another", snag.title])
        XCTAssertEqual(room.snags.last, snag)
        XCTAssertEqual(room.state, .done)
    }

    func testALookAgainNeverAsksAboutAnOwnersSnagAndLeavesItOpen() {
        let snag = owners("Badge overlaps avatar")
        var room = Room(imagePath: "/a.png", screen: "iPhone, profile", snags: [his("Gap"), snag], state: .done, simulator: "iPhone 16")
        XCTAssertEqual(room.checkableSnags.map(\.title), ["Gap"])
        let prompt = Recheck.prompt(imagePath: "/a.png", screen: room.screen, snags: room.checkableSnags)
        XCTAssertFalse(prompt.contains("Badge"))
        // He says nothing is still there: only what he was asked about is ticked off.
        XCTAssertEqual(room.apply(Recheck.Answer(sameScreen: true, stillThere: []), asked: room.checkableSnags.map(\.id)), 1)
        XCTAssertEqual(room.snags.first { $0.id == snag.id }?.status, .open)

        // Only the owner's left open: an agent's look again is refused before any call.
        var book = JobBook(jobs: [Job(name: "Bin Man", round: WalkRound(rooms: [room]))])
        book.open(book.jobs[0].id)
        switch AgentWork.screenToLookAgain(room.id.uuidString, in: book) {
        case .success: XCTFail("nothing he can check")
        case .failure(let refusal): XCTAssertEqual(refusal.message, AgentWork.ownerChecks)
        }
    }

    func testAnOwnersSnagIsNeverInAPromptOrTheNotASnagList() throws {
        let snag = owners("Badge overlaps avatar")
        let jobID = UUID()
        var round = WalkRound(rooms: [Room(imagePath: screenshot("a.png"), snags: [snag], state: .done)])
        let notSnags = NotSnagStore(file: folder.appendingPathComponent("not-snags.json"))
        let rulings = RulingStore(folder: folder.appendingPathComponent("rulings"))
        try rulings.record(snag, on: round.rooms[0], job: "Bin Man", verdict: .missed, by: .owner)

        // Fixed: nothing is kept as his, and its "missed" record stands.
        var fixed = round
        let fixedResult = fixed.rule([(fixed.rooms[0].id, snag.id)], as: .fixed, jobID: jobID, jobName: "Bin Man")
        XCTAssertTrue(fixedResult.decisions.isEmpty)
        _ = RulingRecord.commit(fixedResult, job: jobID, signOffBefore: nil, signOffAfter: nil, notSnags: notSnags, rulings: rulings)
        XCTAssertEqual(rulings.load().first { $0.id == snag.id }?.verdict, .missed)

        // Dismissed by the owner: it doesn't go on the list he is sent, and the "missed" record goes.
        let result = round.rule([(round.rooms[0].id, snag.id)], as: .notASnag, jobID: jobID, jobName: "Bin Man")
        XCTAssertEqual(result.found, 1)
        XCTAssertTrue(result.dismissed.isEmpty)
        XCTAssertEqual(result.withdrawn, [snag.id])
        let (record, problem) = RulingRecord.commit(result, job: jobID, signOffBefore: nil, signOffAfter: nil, notSnags: notSnags, rulings: rulings)
        XCTAssertNil(problem)
        XCTAssertTrue(notSnags.lines(forJob: jobID).isEmpty)
        XCTAssertNil(rulings.load().first { $0.id == snag.id })
        // Undo puts the record back.
        var book = JobBook(jobs: [Job(id: jobID, name: "Bin Man", round: round)])
        try record.undo(&book, notSnags: notSnags, rulings: rulings)
        XCTAssertEqual(rulings.load().first { $0.id == snag.id }?.verdict, .missed)

        // Whatever is on the job, the inspection's prompt doesn't carry it.
        let prompt = Rubric(notSnags: notSnags.lines(forJob: jobID), houseRules: "").prompt(imagePath: "/a.png")
        XCTAssertFalse(prompt.contains("Badge"))
        XCTAssertFalse(prompt.contains("avatar"))
    }

    // MARK: The sign-off record

    func testSigningOffKeepsTheDateAndCounts() throws {
        let at = Date(timeIntervalSince1970: 1_797_000_000)
        var round = WalkRound(rooms: [
            Room(imagePath: "/a.png", snags: [his("Gap", .fixed), his("Pale", .notASnag), his("Wide", .fixed)], state: .done),
            Room(imagePath: "/b.png", state: .done),
        ])
        XCTAssertFalse(WalkRound(rooms: [Room(imagePath: "/a.png", snags: [his("Open")], state: .done)]).canSignOff)
        var notReady = WalkRound(rooms: [Room(imagePath: "/a.png", snags: [his("Open")], state: .done)])
        XCTAssertFalse(notReady.signOff(at: at))
        XCTAssertNil(notReady.signOff)

        XCTAssertTrue(round.signOff(at: at))
        XCTAssertEqual(round.signOff, SignOff(at: at, counts: .init(screens: 2, fixed: 2, dismissed: 1)))
        XCTAssertEqual(round.standingSignOff?.at, at)
        XCTAssertEqual(round.signedOffAt, at)
        XCTAssertEqual(round.signOff?.countsLine, "2 screens, 2 snags fixed and 1 dismissed")

        // Kept on the job between launches, and written so an older Snag still reads the date.
        let data = try JSONEncoder().encode(round)
        let json = try JSONSerialization.jsonObject(with: data) as! [String: Any]
        XCTAssertNotNil(json["signedOffAt"])
        XCTAssertNotNil(json["signOff"])
        XCTAssertEqual(try JSONDecoder().decode(WalkRound.self, from: data), round)
    }

    func testAnOlderSignOffLoadsWithItsDateOnly() throws {
        let old = #"{"startedAt":0,"rooms":[{"imagePath":"/a.png","state":{"done":{}},"snags":[]}],"signedOffAt":100}"#
        let round = try JSONDecoder().decode(WalkRound.self, from: Data(old.utf8))
        XCTAssertEqual(round.signOff, SignOff(at: Date(timeIntervalSinceReferenceDate: 100)))
        XCTAssertNil(round.signOff?.countsLine)
        XCTAssertTrue(round.isSignedOff)
        // Put back by an undo without counts: counted as the screens are.
        var book = JobBook(jobs: [Job(name: "Old", round: round)])
        book.setSignOff(SignOff(at: Date(timeIntervalSinceReferenceDate: 5)), for: book.jobs[0].id)
        XCTAssertEqual(book.jobs[0].round.signOff?.counts, .init(screens: 1, fixed: 0, dismissed: 0))
        book.setSignOff(nil, for: book.jobs[0].id)
        XCTAssertNil(book.jobs[0].round.signOff)
    }

    func testANewOpenSnagUnsignsTheJob() {
        var round = WalkRound(rooms: [Room(imagePath: "/a.png", snags: [his("Gap", .fixed)], state: .done)])
        round.signOff(at: Date())
        XCTAssertTrue(round.isSignedOff)
        // The owner raises one.
        var raised = round
        raised.raise(owners(), on: raised.rooms[0].id)
        XCTAssertNil(raised.signOff)
        XCTAssertFalse(raised.isSignedOff)
        // And fixing it again doesn't bring the old sign-off back: it has to be signed again.
        let id = raised.rooms[0].snags.last!.id
        _ = raised.rule([(raised.rooms[0].id, id)], as: .fixed, jobID: UUID(), jobName: "Bin Man")
        XCTAssertTrue(raised.canSignOff)
        XCTAssertFalse(raised.isSignedOff)
        // Undoing the raise (withdrawing it) leaves the sign-off to the undo to put back.
        var undone = raised
        XCTAssertNotNil(undone.withdraw(id))
        XCTAssertNil(undone.withdraw(round.rooms[0].snags[0].id), "only an owner's snag is withdrawn")
        // Reopening a snag un-signs, as it did.
        var reopened = round
        _ = reopened.rule([(reopened.rooms[0].id, reopened.rooms[0].snags[0].id)], as: .open, jobID: UUID(), jobName: "Bin Man")
        XCTAssertNil(reopened.signOff)
        // New screens un-sign.
        var book = JobBook(jobs: [Job(name: "Bin Man", round: round)])
        book.add([Room(imagePath: "/b.png")], to: book.jobs[0].id)
        XCTAssertNil(book.jobs[0].round.signOff)
    }

    func testListJobsSaysWhenTheOwnerSignedOff() {
        var round = WalkRound(rooms: [Room(imagePath: "/a.png", snags: [his("Gap", .fixed)], state: .done)])
        let at = ISO8601DateFormatter().date(from: "2026-12-15T12:00:00Z")!
        round.signOff(at: at)
        var book = JobBook(jobs: [Job(name: "Bin Man", round: round)])
        let day = SignOff.day(at)
        XCTAssertTrue(day.hasSuffix("December 2026"))
        XCTAssertTrue(call(server(book), "list_jobs").contains(", signed off by the owner on \(day)."), call(server(book), "list_jobs"))
        XCTAssertEqual(SignOff.day(at, timeZone: TimeZone(identifier: "Europe/London")!), "15 December 2026")
        // A sign-off that no longer stands isn't mentioned.
        book.updateRound(of: book.jobs[0].id) { $0.rooms[0].snags[0].status = .open }
        XCTAssertFalse(call(server(book), "list_jobs").contains("signed off"))
    }

    // MARK: The report

    private func reportJob() -> Job {
        let first = Room(imagePath: screenshot("profile.png"), screen: "iPhone, <profile> & \"settings\"", snags: [
            his("Gap under the header", severity: .major),
            Snag(title: "<script>alert('x')</script>", detail: "Breaks </li> & such", severity: .minor, box: Box(x: 0.5, y: 0.5, w: 0.2, h: 0.1)),
            his("Pale label", .fixed),
            his("Rounded corners", .notASnag),
            owners("Badge overlaps avatar", detail: "Owner's words"),
            OwnerSnag.make(title: "Feels cramped", severity: .minor)!,
        ], state: .done)
        let clean = Room(imagePath: screenshot("home.png", width: 1440, height: 900), screen: "Desktop, home", state: .done)
        let gone = Room(imagePath: folder.appendingPathComponent("gone.png").path, screen: "Gone", snags: [his("On a lost screenshot")], state: .done)
        let waiting = Room(imagePath: "/waiting.png", screen: "Not yet")
        return Job(name: "Bin & Man <app>", round: WalkRound(rooms: [first, clean, gone, waiting]))
    }

    func testTheReportListsEverySnagWithItsTextEscaped() {
        let job = reportJob()
        let html = JobReport.html(for: job, at: Date(timeIntervalSince1970: 1_797_000_000), timeZone: TimeZone(identifier: "UTC")!)
        XCTAssertTrue(html.hasPrefix("<!DOCTYPE html>"))
        XCTAssertFalse(html.lowercased().contains("<script"), "no scripts, and none from the snags' text")
        XCTAssertTrue(html.contains("&lt;script&gt;alert(&#39;x&#39;)&lt;/script&gt;"))
        XCTAssertTrue(html.contains("Breaks &lt;/li&gt; &amp; such"))
        XCTAssertTrue(html.contains("<h1>Bin &amp; Man &lt;app&gt;</h1>"))
        XCTAssertTrue(html.contains("iPhone, &lt;profile&gt; &amp; &quot;settings&quot;"))
        for snag in job.round.rooms.prefix(3).flatMap(\.snags) {
            XCTAssertTrue(html.contains(JobReport.escape(snag.title)), "lists \(snag.title)")
        }
        XCTAssertFalse(html.contains("Not yet"), "a screen not inspected is left out")
        XCTAssertTrue(html.contains("1 screen not inspected yet is left out."))
        XCTAssertTrue(html.contains("Raised by the owner"))
        XCTAssertTrue(html.contains("2 snags were raised by the owner, not the inspector."))
        XCTAssertTrue(html.contains("<h3 class=\"open\">Open</h3>"))
        XCTAssertTrue(html.contains("<h3 class=\"fixed\">Fixed</h3>"))
        XCTAssertTrue(html.contains("<h3 class=\"dismissed\">Dismissed as not a snag</h3>"))
        XCTAssertTrue(html.contains("No snags on this screen."))
        XCTAssertTrue(html.contains("The screenshot isn't available."))
        XCTAssertTrue(html.contains("Not signed off: 5 snags still open."))
        // Numbered marks: one per snag on the first screen, numbered as the list is.
        XCTAssertEqual(html.components(separatedBy: "<span class=\"mark").count - 1, 6)
        XCTAssertTrue(html.contains("<li value=\"6\">"))
    }

    func testTheReportReachesForNothingOutsideItself() {
        let html = JobReport.html(for: reportJob())
        let lower = html.lowercased()
        XCTAssertFalse(lower.contains("http://"))
        XCTAssertFalse(lower.contains("https://"))
        XCTAssertFalse(lower.contains("url("))
        XCTAssertFalse(lower.contains("@import"))
        XCTAssertFalse(lower.contains("<link"))
        XCTAssertFalse(lower.contains("<iframe"))
        XCTAssertFalse(lower.contains(" on") && lower.range(of: #"\son[a-z]+="#, options: .regularExpression) != nil, "no event handlers")
        // Every picture is in the file.
        let sources = html.components(separatedBy: "src=\"").dropFirst().map { String($0.prefix(23)) }
        XCTAssertEqual(sources.count, 2)
        XCTAssertTrue(sources.allSatisfy { $0 == "data:image/jpeg;base64," })
        XCTAssertTrue(html.contains("default-src 'none'; img-src data:"))
        XCTAssertTrue(html.contains("prefers-color-scheme: dark"))
        XCTAssertTrue(html.contains("@media print"))
        // A page's address is shown as text, never loaded.
        var job = reportJob()
        job.round.rooms[1].web = WebOrigin(url: "https://example.com/<a>", size: .desktop, look: .light)
        let withWeb = JobReport.html(for: job)
        XCTAssertTrue(withWeb.contains("https://example.com/&lt;a&gt;"))
        XCTAssertFalse(withWeb.lowercased().contains("src=\"http"))
        XCTAssertFalse(withWeb.lowercased().contains("href"))
    }

    func testTheReportSaysWhenTheOwnerSignedOff() {
        var round = WalkRound(rooms: [Room(imagePath: "/missing.png", snags: [his("Gap", .fixed), his("Pale", .notASnag)], state: .done)])
        let at = ISO8601DateFormatter().date(from: "2026-12-15T12:00:00Z")!
        round.signOff(at: at)
        let html = JobReport.html(for: Job(name: "Bin Man", round: round), at: at, timeZone: TimeZone(identifier: "UTC")!) { _ in nil }
        XCTAssertTrue(html.contains("Signed off by the owner on 15 December 2026, with 1 screen, 1 snag fixed and 1 dismissed."), html)
        XCTAssertTrue(JobReport.html(for: Job(name: "Empty"), picture: { _ in nil }).contains("No screens inspected yet."))
        XCTAssertTrue(JobReport.html(for: Job(name: "Clean", round: WalkRound(rooms: [Room(imagePath: "/x.png", state: .done)])), picture: { _ in nil })
            .contains("Not signed off yet."))
        XCTAssertEqual(JobReport.fileName(for: Job(name: "Bin/Man: app"), at: at, timeZone: TimeZone(identifier: "UTC")!), "Bin-Man- app snag report 2026-12-15.html")
    }

    func testAnEmbeddedScreenshotIsSmallAndTheRightWayUp() throws {
        let big = try XCTUnwrap(JobReport.picture(at: screenshot("big.png", width: 3200, height: 1000)))
        XCTAssertEqual(big.width, JobReport.maxPixels)
        XCTAssertEqual(big.height, 500)
        XCTAssertEqual(big.jpeg.prefix(2), Data([0xFF, 0xD8]), "a JPEG")
        // A photo saved on its side (orientation 6) comes out turned upright.
        let turned = try XCTUnwrap(JobReport.picture(at: screenshot("turned.jpg", width: 200, height: 100, orientation: 6, type: "public.jpeg")))
        XCTAssertEqual(turned.width, 100)
        XCTAssertEqual(turned.height, 200)
        XCTAssertNil(JobReport.picture(at: folder.appendingPathComponent("nothing.png").path))
    }

    func testWritingTheReportGoesOnlyWhereAsked() throws {
        let file = folder.appendingPathComponent("picked.html")
        let before = try FileManager.default.contentsOfDirectory(atPath: folder.path)
        try JobReport.write("<!DOCTYPE html><p>hi</p>", to: file)
        let after = try FileManager.default.contentsOfDirectory(atPath: folder.path)
        XCTAssertEqual(Set(after).subtracting(before), ["picked.html"])
        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), "<!DOCTYPE html><p>hi</p>")
    }

    // MARK: Review fixes

    func testOneNumberForASnagInTheAppTheCopiedListAndTheReport() {
        let first = his("First"), dismissed = his("Dismissed", .notASnag), third = his("Third", severity: .major)
        let room = Room(imagePath: "/missing.png", screen: "Home", snags: [first, dismissed, third], state: .done)
        XCTAssertEqual(room.number(of: first.id), 1)
        XCTAssertEqual(room.number(of: dismissed.id), 2)
        XCTAssertEqual(room.number(of: third.id), 3)
        XCTAssertNil(room.number(of: UUID()))
        let round = WalkRound(rooms: [room])
        let markdown = JobSheet.markdown(for: round)
        XCTAssertTrue(markdown.contains("1. **First**"))
        XCTAssertTrue(markdown.contains("3. **Third**"), "the dismissed one keeps its place: \(markdown)")
        XCTAssertFalse(markdown.contains("2. **"))
        let html = JobReport.html(for: Job(name: "Bin Man", round: round)) { _ in nil }
        XCTAssertTrue(html.contains("<li value=\"1\"><p><b>First</b>"))
        XCTAssertTrue(html.contains("<li value=\"2\"><p><b>Dismissed</b>"))
        XCTAssertTrue(html.contains("<li value=\"3\"><p><b>Third</b>"))
    }

    func testRepeatedIdsInADamagedFileAreMadeUniqueAndTheReportDoesntCrash() throws {
        let snag = his("Gap")
        let room = Room(imagePath: "/a.png", snags: [snag, snag], state: .done)
        let book = JobBook(jobs: [Job(name: "A", round: WalkRound(rooms: [room])), Job(name: "B", round: WalkRound(rooms: [room]))])
        // The report copes with a screen holding one id twice.
        XCTAssertTrue(JobReport.html(for: book.jobs[0], picture: { _ in nil }).contains("Gap"))
        let report = LoadReport()
        let back = try report.decoder().decode(JobBook.self, from: try JSONEncoder().encode(book))
        let rooms = back.jobs.flatMap(\.round.rooms)
        XCTAssertEqual(Set(rooms.map(\.id)).count, 2)
        XCTAssertEqual(Set(rooms.flatMap(\.snags).map(\.id)).count, 4)
        XCTAssertEqual(rooms.flatMap(\.snags).count, 4, "nothing is lost")
        XCTAssertEqual(rooms[0].snags[0].id, snag.id, "the first keeps its id")
        XCTAssertTrue(report.lostAnything, "noted, so the file as it was is kept aside")
    }

    func testAnUndoneRemovalOfAScreenMidCallComesBackHeld() {
        var book = JobBook(jobs: [Job(name: "A", round: WalkRound(rooms: [Room(imagePath: "/a.png", state: .inspecting), Room(imagePath: "/b.png")]))])
        let jobID = book.jobs[0].id
        let midCall = book.removeRoom(book.jobs[0].round.rooms[0].id)!
        let queued = book.removeRoom(book.jobs[0].round.rooms[0].id)!
        XCTAssertTrue(book.restore(midCall.room, at: midCall.index, in: jobID))
        XCTAssertTrue(book.restore(queued.room, at: queued.index, in: jobID))
        let rooms = book.jobs[0].round.rooms
        XCTAssertTrue(rooms.first { $0.id == midCall.room.id }!.isHeld, "no paid call starts by itself")
        XCTAssertTrue(rooms.first { $0.id == queued.room.id }!.isQueued, "one that was only queued goes back in the queue")
        XCTAssertFalse(book.hasWaiting && rooms.filter(\.isQueued).map(\.id).contains(midCall.room.id))
    }

    func testAnAgentIsntKeptWaitingForScreensTheOwnerHeldBack() {
        var held = Room(imagePath: "/a.png")
        held.held = true
        XCTAssertFalse(AgentWork.unfinished(held))
        XCTAssertTrue(AgentWork.unfinished(Room(imagePath: "/b.png")))
        XCTAssertTrue(AgentWork.unfinished(Room(imagePath: "/c.png", state: .inspecting)))
        XCTAssertFalse(AgentWork.unfinished(Room(imagePath: "/d.png", state: .done)))
    }

    func testAFreshCaptureCarriesTheOwnersSnagsAcrossInAnyState() {
        let origin = WebOrigin(url: "http://localhost:3000/", size: .phone, look: .dark, slice: 2)
        let fixedOwn = { () -> Snag in var s = self.owners("Fixed own"); s.status = .fixed; return s }()
        let dismissedOwn = { () -> Snag in var s = self.owners("Dismissed own"); s.status = .notASnag; return s }()
        var old = Room(imagePath: "/old.png", snags: [his("His, fixed", .fixed), fixedOwn, dismissedOwn], state: .done)
        old.web = origin
        var book = JobBook(jobs: [Job(name: "Site", round: WalkRound(rooms: [old]))])
        var top = Room(imagePath: "/new-1.png"); top.web = WebOrigin(url: origin.url, size: .phone, look: .dark, slice: 1)
        var same = Room(imagePath: "/new-2.png"); same.web = origin
        book.add([top, same], to: book.jobs[0].id, replacing: [old.id])
        let rooms = book.jobs[0].round.rooms
        XCTAssertEqual(rooms.count, 2)
        XCTAssertTrue(rooms[0].snags.isEmpty)
        XCTAssertEqual(rooms[1].snags.map(\.title), ["Fixed own", "Dismissed own"], "to the same place down the page; his own go")
        XCTAssertEqual(rooms[1].snags.map(\.status), [.fixed, .notASnag])
    }

    func testPuttingBackADismissedOwnersSnagKeepsItAsOneHeMissed() throws {
        let snag = owners()
        var round = WalkRound(rooms: [Room(imagePath: screenshot("a.png"), snags: [snag], state: .done)])
        let rulings = RulingStore(folder: folder.appendingPathComponent("rulings"))
        let notSnags = NotSnagStore(file: folder.appendingPathComponent("not-snags.json"))
        try rulings.record(snag, on: round.rooms[0], job: "Bin Man", verdict: .missed, by: .owner)
        let jobID = UUID()
        let dismissed = round.rule([(round.rooms[0].id, snag.id)], as: .notASnag, jobID: jobID, jobName: "Bin Man")
        _ = RulingRecord.commit(dismissed, job: jobID, signOffBefore: nil, signOffAfter: nil, notSnags: notSnags, rulings: rulings)
        XCTAssertNil(rulings.load().first { $0.id == snag.id })
        let back = round.rule([(round.rooms[0].id, snag.id)], as: .open, jobID: jobID, jobName: "Bin Man")
        _ = RulingRecord.commit(back, job: jobID, signOffBefore: nil, signOffAfter: nil, notSnags: notSnags, rulings: rulings)
        XCTAssertEqual(rulings.load().first { $0.id == snag.id }?.verdict, .missed)
        // Reopening a fixed one leaves its record alone.
        _ = round.rule([(round.rooms[0].id, snag.id)], as: .fixed, jobID: jobID, jobName: "Bin Man")
        XCTAssertTrue(round.rule([(round.rooms[0].id, snag.id)], as: .open, jobID: jobID, jobName: "Bin Man").decisions.isEmpty)
    }

    func testAnUndoKeepsARulingWhoseScreenshotCopyHasGone() throws {
        let snag = his("Gap", .fixed)
        let room = Room(imagePath: screenshot("a.png"), snags: [snag], state: .done)
        let rulings = RulingStore(folder: folder.appendingPathComponent("rulings"))
        try rulings.record(snag, on: room, job: "Bin Man", verdict: .real, by: .owner)
        let before = rulings.load()
        XCTAssertEqual(before.count, 1)
        try FileManager.default.removeItem(at: rulings.screens)
        rulings.forget(snag.id)
        rulings.replace([snag.id], with: before)
        XCTAssertEqual(rulings.load(), before, "kept, date and all, though its copy has gone")
    }

    func testANotASnagListThatCantBeReadJustNowIsLeftAloneAndADamagedOneIsKeptAside() throws {
        let file = folder.appendingPathComponent("not-snags.json")
        let store = NotSnagStore(file: file)
        try store.save([.init(line: "Gap: wide", jobID: UUID(), job: "A")])
        let good = try Data(contentsOf: file)
        // Can't be read just now: nothing is saved over it or moved.
        struct Busy: Error {}
        XCTAssertTrue(store.read(contents: { _ in throw Busy() }).cantReadNow)
        XCTAssertNil(store.keepDamagedAside(contents: { _ in throw Busy() }))
        XCTAssertEqual(try Data(contentsOf: file), good)
        XCTAssertNotNil(NotSnagStore.CantReadNow().errorDescription)
        // Damaged: kept aside, and the owner can be told where.
        try Data("not json".utf8).write(to: file)
        let kept = try XCTUnwrap(store.keepDamagedAside())
        XCTAssertEqual(try String(contentsOf: kept, encoding: .utf8), "not json")
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
        XCTAssertTrue(NotSnagStore.keptAsideNotice(kept).contains("couldn't be read"))
        // Partly damaged: a copy is kept and the readable part stays.
        try Data(#"["Old words", 5, {"line":"Gap: wide"}]"#.utf8).write(to: file)
        XCTAssertNotNil(store.keepDamagedAside())
        XCTAssertEqual(store.load(), ["Old words", "Gap: wide"])
        XCTAssertNil(store.keepDamagedAside(), "nothing more to do")
    }

    func testAVolumeWithoutLocksDoesntStopSnagOpening() {
        let lockFolder = folder.appendingPathComponent("lock")
        switch InstanceLock.acquire(in: lockFolder, tryLock: { _ in ENOTSUP }) {
        case .unavailable: break
        default: XCTFail("no lock to be had is not another copy holding it")
        }
        switch InstanceLock.acquire(in: lockFolder, tryLock: { _ in EWOULDBLOCK }) {
        case .held: break
        default: XCTFail("someone else has it")
        }
    }

    func testTheAppsSignOffLineAndCountsLeaveOutNothing() {
        let at = ISO8601DateFormatter().date(from: "2026-12-15T12:00:00Z")!
        let utc = TimeZone(identifier: "UTC")!
        XCTAssertEqual(SignOff(at: at).lineInApp(timeZone: utc), "Signed off on 15 December 2026")
        XCTAssertEqual(SignOff(at: at).line(timeZone: utc), "Signed off by the owner on 15 December 2026")
        XCTAssertEqual(SignOff(at: at, counts: .init(screens: 3, fixed: 0, dismissed: 0)).countsLine, "3 screens")
        XCTAssertEqual(SignOff(at: at, counts: .init(screens: 1, fixed: 2, dismissed: 0)).countsLine, "1 screen and 2 snags fixed")
        XCTAssertEqual(SignOff(at: at, counts: .init(screens: 2, fixed: 0, dismissed: 1)).countsLine, "2 screens and 1 snag dismissed")
        XCTAssertEqual(SignOff(at: at, counts: .init(screens: 2, fixed: 1, dismissed: 4)).countsLine, "2 screens, 1 snag fixed and 4 dismissed")
        XCTAssertEqual(OwnerSnag.markInApp, "Added by you")
        XCTAssertEqual(SignOff(at: at, counts: .init(screens: 3, fixed: 2, dismissed: 0)).spokenInApp(timeZone: utc),
                       "Signed off on 15 December 2026. 3 screens and 2 snags fixed.")
        XCTAssertEqual(SignOff(at: at).spokenInApp(timeZone: utc), "Signed off on 15 December 2026.")
    }

    func testHeSpeaksForHimselfWhenHeWontLookAgainAndAnAgentIsToldAboutHim() {
        XCTAssertEqual(LookAgain.said(LookAgain.unchanged), "This picture hasn't changed since I looked. Save a new screenshot over it, or add the new one.")
        XCTAssertEqual(LookAgain.said(LookAgain.notShowing), "Put this screen back up in the watched window, then click me.")
        XCTAssertEqual(LookAgain.said("Something else."), "Something else.")
        XCTAssertTrue(LookAgain.unchanged.contains("since he looked"), "an agent is told about him")
    }

    /// A sample report from made-up data, to open and look at. Run with SNAG_REPORT_SAMPLE set to the
    /// file to write: `SNAG_REPORT_SAMPLE=/tmp/report.html swift test --filter BattleOwnerTests/testWriteASampleReport`.
    func testWriteASampleReport() throws {
        guard let path = ProcessInfo.processInfo.environment["SNAG_REPORT_SAMPLE"] else { return }
        let profile = Room(imagePath: screenshot("profile.png"), screen: "iPhone, profile", snags: [
            Snag(title: "Gap under the header", detail: "Far more space under the header than above the first row.", severity: .major,
                 box: Box(x: 0.05, y: 0.14, w: 0.9, h: 0.08)),
            Snag(title: "Badge text clipped", detail: "The last letter of the badge is cut off at its right edge.", severity: .minor,
                 box: Box(x: 0.58, y: 0.42, w: 0.3, h: 0.1), claim: "Widened the badge."),
            Snag(title: "Label colour too pale", detail: "Grey on grey, hard to read.", severity: .minor, box: Box(x: 0.1, y: 0.6, w: 0.5, h: 0.05), status: .fixed),
            Snag(title: "Rounded corners on the card", detail: "Corners differ from the rest of the app.", severity: .minor,
                 box: Box(x: 0.05, y: 0.3, w: 0.9, h: 0.2), status: .notASnag),
            OwnerSnag.make(title: "Avatar sits low", detail: "It should line up with the name.", severity: .minor, at: (x: 0.2, y: 0.25))!,
            OwnerSnag.make(title: "Scrolling stutters", severity: .major)!,
        ], state: .done, simulator: "iPhone 16 Pro")
        var clean = Room(imagePath: screenshot("home.png", width: 1440, height: 900), screen: "Desktop, home", snags: [
            Snag(title: "Logo not centred", detail: "Sits 6px left of centre.", severity: .minor, box: Box(x: 0.4, y: 0.02, w: 0.2, h: 0.08), status: .fixed),
        ], state: .done)
        clean.web = WebOrigin(url: "localhost:3000/", size: .desktop, look: .dark)
        let job = Job(name: "Bin Man", round: WalkRound(rooms: [profile, clean, Room(imagePath: "/waiting.png")]))
        try JobReport.write(JobReport.html(for: job), to: URL(fileURLWithPath: path))
    }
}
