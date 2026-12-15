import CoreGraphics
import ImageIO
import XCTest
@testable import SnagCore

/// Stopping and carrying on, undo, putting back, the keyboard, looking again only at what can have
/// changed, the owner's rulings reaching the agent, and the agents' allowance across jobs.
final class BattleInteractionTests: XCTestCase {
    private var folder: URL!

    override func setUp() {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("snag-interaction-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDown() { try? FileManager.default.removeItem(at: folder) }

    // MARK: Helpers

    private func snag(_ title: String, status: SnagStatus = .open, claim: String? = nil, query: String? = nil,
                      overruled: String? = nil, stillThere: Date? = nil, id: UUID = UUID()) -> Snag {
        Snag(id: id, title: title, detail: "Detail.", severity: .minor, box: Box(x: 0.1, y: 0.1, w: 0.2, h: 0.2), status: status,
             claim: claim, query: query, overruled: overruled, stillThere: stillThere)
    }

    @discardableResult
    private func png(_ name: String, width: Int = 40, height: Int = 20, grey: CGFloat = 0.5, orientation: Int? = nil,
                     type: String = "public.png") -> String {
        let space = CGColorSpace(name: CGColorSpace.sRGB)!
        let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.setFillColor(CGColor(srgbRed: grey, green: grey, blue: grey, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let url = folder.appendingPathComponent(name)
        let destination = CGImageDestinationCreateWithURL(url as CFURL, type as CFString, 1, nil)!
        let properties = orientation.map { [kCGImagePropertyOrientation: $0] as CFDictionary }
        CGImageDestinationAddImage(destination, context.makeImage()!, properties)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        return url.path
    }

    private var notSnags: NotSnagStore { NotSnagStore(file: folder.appendingPathComponent("not-snags.json")) }
    private var rulings: RulingStore { RulingStore(folder: folder.appendingPathComponent("rulings", isDirectory: true)) }
    private var inbox: ClaimInbox { ClaimInbox(folder: folder.appendingPathComponent("inbox", isDirectory: true)) }

    private func server(_ book: JobBook) -> AgentServer {
        var server = AgentServer(version: "1.0", inbox: inbox, book: { book }, screenshot: { _ in Data([1]) })
        server.requests = RequestBox(folder: folder.appendingPathComponent("requests", isDirectory: true))
        server.sleep = { _ in }
        return server
    }

    private func call(_ server: AgentServer, _ tool: String, _ arguments: [String: Any] = [:]) -> (text: String, isError: Bool) {
        let line = AgentServer.encode(["jsonrpc": "2.0", "id": 1, "method": "tools/call", "params": ["name": tool, "arguments": arguments]])
        let reply = try! JSONSerialization.jsonObject(with: Data(server.handle(line: line)!.utf8)) as! [String: Any]
        let result = reply["result"] as! [String: Any]
        let content = result["content"] as! [[String: Any]]
        return (content[0]["text"] as! String, result["isError"] as! Bool)
    }

    // MARK: C, D. Holding screens back

    func testHeldScreensAreSkippedByTheQueueAndCarryOnPutsThemBack() {
        let a = Room(imagePath: "/a.png"), b = Room(imagePath: "/b.png")
        let other = Room(imagePath: "/c.png")
        var book = JobBook(jobs: [Job(name: "Bin Man", round: WalkRound(rooms: [a, b])), Job(name: "Caley", round: WalkRound(rooms: [other]))])
        let binMan = book.jobs[0].id
        XCTAssertEqual(book.hold(job: binMan), 2)
        XCTAssertEqual(book.heldCount, 2)
        XCTAssertEqual(book.jobs[0].round.heldCount, 2)
        XCTAssertFalse(book.jobs[0].round.isInspecting, "held screens don't make him look busy")
        XCTAssertEqual(book.claimNextWaiting()?.id, other.id, "the other job's screen still goes")
        XCTAssertNil(book.claimNextWaiting(), "held screens are skipped")
        XCTAssertFalse(book.hasWaiting)
        // A screen added afterwards isn't held.
        let late = Room(imagePath: "/d.png")
        book.add([late], to: binMan)
        XCTAssertEqual(book.claimNextWaiting()?.id, late.id)
        // Signed out: a doomed call fails the queued ones only.
        book.failWaiting("Signed out.")
        XCTAssertEqual(book.heldCount, 2)
        XCTAssertEqual(book.release(job: binMan), 2)
        XCTAssertEqual(book.claimNextWaiting()?.id, a.id)
    }

    func testStoppingMidCallHoldsTheScreenAndClosingMarksTheRestNotGotTo() {
        var book = JobBook(jobs: [Job(name: "Bin Man", round: WalkRound(rooms: [Room(imagePath: "/a.png"), Room(imagePath: "/b.png"), Room(imagePath: "/c.png")]))])
        let running = book.claimNextWaiting()!.id
        book.holdInspecting([running])
        XCTAssertTrue(book.room(running)!.isHeld)
        // Closing: the queued and running ones are marked; held ones stay held.
        let queued = book.jobs[0].round.rooms[1].id
        _ = book.claimNextWaiting()
        book.interruptUnfinished()
        XCTAssertTrue(book.room(running)!.isHeld)
        XCTAssertEqual(book.room(queued)!.state, .failed(WalkRoundStore.interrupted))
        XCTAssertEqual(book.jobs[0].round.rooms[2].state, .failed(WalkRoundStore.interrupted))
    }

    func testHeldScreensSurviveASaveAndRelaunchStillHeld() throws {
        let store = JobStore(file: folder.appendingPathComponent("jobs.json"), legacy: WalkRoundStore(file: folder.appendingPathComponent("walk-round.json")))
        var book = JobBook(jobs: [Job(name: "Bin Man", round: WalkRound(rooms: [Room(imagePath: "/a.png"), Room(imagePath: "/b.png")]))])
        book.hold(job: nil)
        _ = book.claimNextWaiting()
        try store.write(book)
        let restored = store.restore { _ in true }
        XCTAssertNil(restored.keptAside)
        XCTAssertFalse(restored.partlyRead)
        XCTAssertTrue(restored.book.jobs[0].round.rooms.allSatisfy(\.isHeld), "held, and not turned into 'Snag closed before he got to this one'")
        XCTAssertFalse(restored.book.hasWaiting, "a relaunch doesn't start them")
    }

    func testAnOlderJobsFileWithoutTheNewFieldsLoadsWithNothingLost() throws {
        let json = #"{"version":1,"openID":"11111111-1111-1111-1111-111111111111","jobs":[{"id":"11111111-1111-1111-1111-111111111111","name":"Old","round":{"startedAt":0,"rooms":[{"id":"22222222-2222-2222-2222-222222222222","imagePath":"/s/a.png","state":{"done":{}},"snags":[{"title":"Gap","detail":"Wide","severity":"major","box":{"x":0,"y":0,"w":0.1,"h":0.1},"status":"open","query":"On purpose"}]}]}}]}"#
        let report = LoadReport()
        let book = try report.decoder().decode(JobBook.self, from: Data(json.utf8))
        XCTAssertFalse(report.lostAnything, report.notes.joined(separator: "; "))
        let room = book.jobs[0].round.rooms[0]
        XCTAssertFalse(room.held)
        XCTAssertNil(room.inspectedPrint)
        XCTAssertNil(room.snags[0].overruled)
        XCTAssertNil(room.snags[0].stillThere)
        // And the new fields come back as they went.
        var changed = book
        changed.updateRoom(room.id) { $0.held = true; $0.inspectedPrint = "sha256:ab"; $0.snags[0].overruled = "Why"; $0.snags[0].stillThere = Date(timeIntervalSince1970: 100) }
        let again = try JSONDecoder().decode(JobBook.self, from: JSONEncoder().encode(changed))
        XCTAssertEqual(again, changed)
    }

    func testTheCostCardSaysWhatItCostsAndHasANotNow() {
        let card = FirstRun.goAhead(screens: 3, limit: 40)
        XCTAssertEqual(card.body, "Each screen is one Claude Code request, paid from your Claude account: about 6 cents a screen on the default model, so about 18 cents for these 3 screens. Nothing has been sent yet. He takes on at most 40 new screens at a time. Change that, or the model, in Settings.")
        XCTAssertEqual(FirstRun.notNow, "Not now")
    }

    // MARK: E, F, I. Rulings, undo and redo

    private func ruled(_ status: SnagStatus, on snags: [Snag], picks: [Int]? = nil, forgetting: [NotSnagStore.Entry] = [])
        -> (book: JobBook, record: RulingRecord, jobID: Job.ID, roomID: Room.ID) {
        let path = png("screen.png")
        let room = Room(imagePath: path, screen: "Phone, home", snags: snags, state: .done)
        var book = JobBook(jobs: [Job(name: "Bin Man", round: WalkRound(rooms: [room], signedOffAt: nil))])
        let jobID = book.jobs[0].id
        var round = book.jobs[0].round
        let chosen = (picks ?? Array(snags.indices)).map { (room.id, snags[$0].id) }
        let result = round.rule(chosen, as: status, jobID: jobID, jobName: "Bin Man")
        book.open = Job(id: jobID, name: "Bin Man", round: round)
        let (record, problem) = RulingRecord.commit(result, job: jobID, signedOffBefore: nil, signedOffAfter: round.signedOffAt,
                                                    notSnags: notSnags, rulings: rulings, forgetting: forgetting)
        XCTAssertNil(problem)
        return (book, record, jobID, room.id)
    }

    func testUndoAndRedoOfNotASnagRestoreStatusClaimQueryTheDismissalAndTheRuling() throws {
        let queried = snag("Gap", query: "Deliberate")
        var (book, record, _, _) = ruled(.notASnag, on: [queried])
        XCTAssertEqual(book.room(record.before[0].room)!.snags[0].status, .notASnag)
        XCTAssertEqual(notSnags.entries().map(\.line), ["Gap: Detail."])
        XCTAssertEqual(rulings.load().map(\.verdict), [.notASnag])

        try record.undo(&book, notSnags: notSnags, rulings: rulings)
        let back = book.room(record.before[0].room)!.snags[0]
        XCTAssertEqual(back, queried, "status, claim and query as they were")
        XCTAssertEqual(notSnags.entries(), [], "the dismissal it added is gone")
        XCTAssertEqual(rulings.load(), [], "and so is the ruling")

        try record.redo(&book, notSnags: notSnags, rulings: rulings)
        XCTAssertEqual(book.room(record.before[0].room)!.snags[0].status, .notASnag)
        XCTAssertEqual(notSnags.entries().map(\.line), ["Gap: Detail."])
        XCTAssertEqual(rulings.load().map(\.verdict), [.notASnag])
    }

    func testUndoOfFixedRestoresTheAgentsClaimAndForgetsTheRuling() throws {
        let claimed = snag("Gap", claim: "Centred it")
        var (book, record, _, _) = ruled(.fixed, on: [claimed])
        XCTAssertEqual(rulings.load().map(\.verdict), [.real])
        try record.undo(&book, notSnags: notSnags, rulings: rulings)
        XCTAssertEqual(book.room(record.before[0].room)!.snags[0].claim, "Centred it")
        XCTAssertEqual(rulings.load(), [])
        try record.redo(&book, notSnags: notSnags, rulings: rulings)
        XCTAssertEqual(rulings.load().map(\.verdict), [.real])
    }

    func testUndoOfReopenPutsBackTheRulingItForgot() throws {
        let fixedSnag = snag("Gap", status: .fixed)
        // A ruling already on record for it.
        let path = png("screen.png")
        let room = Room(imagePath: path, snags: [fixedSnag], state: .done)
        try rulings.record(fixedSnag, on: room, job: "Bin Man", verdict: .real, by: .lookAgain, at: Date(timeIntervalSince1970: 1_000_000))
        var (book, record, _, _) = ruled(.open, on: [fixedSnag])
        XCTAssertEqual(rulings.load(), [], "reopening forgets it")
        try record.undo(&book, notSnags: notSnags, rulings: rulings)
        XCTAssertEqual(book.room(record.before[0].room)!.snags[0].status, .fixed)
        let back = rulings.load()
        XCTAssertEqual(back.map(\.verdict), [.real])
        XCTAssertEqual(back.first?.by, .lookAgain)
        XCTAssertEqual(back.first?.at, Date(timeIntervalSince1970: 1_000_000))
        try record.redo(&book, notSnags: notSnags, rulings: rulings)
        XCTAssertEqual(rulings.load(), [])
    }

    func testABatchIsOneRecordAndUndoesWhole() throws {
        let one = snag("Gap", claim: "a"), two = snag("Edge", claim: "b"), three = snag("Left alone")
        var (book, record, _, roomID) = ruled(.fixed, on: [one, two, three], picks: [0, 1])
        XCTAssertEqual(record.before.count, 2)
        XCTAssertEqual(book.room(roomID)!.snags.map(\.status), [.fixed, .fixed, .open])
        try record.undo(&book, notSnags: notSnags, rulings: rulings)
        XCTAssertEqual(book.room(roomID)!.snags, [one, two, three])
    }

    func testStillASnagKeepsTheAgentsReasonAndFixingClearsIt() {
        let queried = snag("Gap", query: "Matches the design")
        var round = WalkRound(rooms: [Room(imagePath: "/a.png", snags: [queried], state: .done)])
        let id = round.rooms[0].id
        _ = round.rule([(id, queried.id)], as: .open, jobID: UUID(), jobName: "Bin Man")
        XCTAssertEqual(round.rooms[0].snags[0].overruled, "Matches the design")
        XCTAssertNil(round.rooms[0].snags[0].query)
        XCTAssertTrue(round.rooms[0].snags[0].isOverruled)
        _ = round.rule([(id, queried.id)], as: .fixed, jobID: UUID(), jobName: "Bin Man")
        XCTAssertNil(round.rooms[0].snags[0].overruled, "cleared once fixed")
        // Reopening a fixed one isn't overruling anything.
        _ = round.rule([(id, queried.id)], as: .open, jobID: UUID(), jobName: "Bin Man")
        XCTAssertNil(round.rooms[0].snags[0].overruled)
    }

    func testPutBackReopensAndForgetsExactlyOneDismissal() throws {
        let dismissed = snag("Gap", status: .notASnag)
        let otherJob = UUID()
        // The same words on another job, and other words on this one, stay.
        var (book, record, jobID, roomID) = ruled(.open, on: [dismissed])
        _ = (book, record)
        try notSnags.restore([NotSnagStore.Entry(line: "Gap: Detail.", jobID: jobID, job: "Bin Man"),
                              NotSnagStore.Entry(line: "Gap: Detail.", jobID: otherJob, job: "Caley"),
                              NotSnagStore.Entry(line: "Edge: Detail.", jobID: jobID, job: "Bin Man")])
        let entry = NotSnagStore.Entry(line: NotSnagStore.line(for: dismissed), jobID: jobID, job: "Bin Man")
        let path = book.room(roomID)!.imagePath
        var round = WalkRound(rooms: [Room(id: roomID, imagePath: path, snags: [dismissed], state: .done)])
        let result = round.rule([(roomID, dismissed.id)], as: .open, jobID: jobID, jobName: "Bin Man")
        XCTAssertEqual(round.rooms[0].snags[0].status, .open)
        let put = RulingRecord.commit(result, job: jobID, signedOffBefore: nil, signedOffAfter: nil, notSnags: notSnags, rulings: rulings, forgetting: [entry])
        XCTAssertEqual(put.record.dismissalsForgotten, [entry])
        XCTAssertEqual(Set(notSnags.entries().map { "\($0.line)|\($0.jobID == jobID)" }), ["Gap: Detail.|false", "Edge: Detail.|true"])
        // Undo puts that one dismissal back.
        var putBook = JobBook(jobs: [Job(id: jobID, name: "Bin Man", round: round)])
        try put.record.undo(&putBook, notSnags: notSnags, rulings: rulings)
        XCTAssertEqual(putBook.room(roomID)!.snags[0].status, .notASnag)
        XCTAssertEqual(notSnags.entries().count, 3)
    }

    func testNotSnagStoreAddReturnsOnlyWhatWasNew() throws {
        let gap = snag("Gap")
        XCTAssertEqual(try notSnags.add([(gap, nil, nil)]).count, 1)
        XCTAssertEqual(try notSnags.add([(gap, nil, nil)]).count, 0, "already there")
        XCTAssertEqual(try notSnags.remove([NotSnagStore.Entry(line: "Gap: Detail.")]).count, 1)
        XCTAssertEqual(notSnags.entries(), [])
    }

    // MARK: E. Removing a screen

    func testRemovingAScreenAndUndoingPutsItBackInPlaceWithItsSnags() {
        let a = Room(imagePath: "/a.png", snags: [snag("One")], state: .done)
        let b = Room(imagePath: "/b.png", snags: [snag("Two")], state: .done)
        let c = Room(imagePath: "/c.png", state: .inspecting)
        var book = JobBook(jobs: [Job(name: "Bin Man", round: WalkRound(rooms: [a, b, c]))])
        let removed = book.removeRoom(b.id)!
        XCTAssertEqual(removed.index, 1)
        XCTAssertEqual(book.jobs[0].round.rooms.map(\.id), [a.id, c.id])
        XCTAssertTrue(book.restore(removed.room, at: removed.index, in: removed.job))
        XCTAssertEqual(book.jobs[0].round.rooms.map(\.id), [a.id, b.id, c.id])
        XCTAssertEqual(book.room(b.id), b, "with its snags")
        XCTAssertFalse(book.restore(removed.room, at: 0, in: removed.job), "not twice")
        // One removed mid-call comes back waiting.
        let gone = book.removeRoom(c.id)!
        book.restore(gone.room, at: gone.index, in: gone.job)
        XCTAssertEqual(book.room(c.id)?.state, .waiting)
    }

    // MARK: G. The keyboard

    func testNextAndPreviousSnagWrapAcrossScreens() {
        let one = snag("One"), two = snag("Two"), shut = snag("Shut", status: .fixed), three = snag("Three")
        let a = Room(imagePath: "/a.png", snags: [one, two], state: .done)
        let empty = Room(imagePath: "/b.png", snags: [shut], state: .done)
        let c = Room(imagePath: "/c.png", snags: [three], state: .done)
        let round = WalkRound(rooms: [a, empty, c])
        XCTAssertEqual(round.neighbourSnag(of: (a.id, one.id), forward: true)?.snag, two.id)
        XCTAssertEqual(round.neighbourSnag(of: (a.id, two.id), forward: true)?.snag, three.id, "past a screen with none open")
        XCTAssertEqual(round.neighbourSnag(of: (c.id, three.id), forward: true)?.snag, one.id, "round to the start")
        XCTAssertEqual(round.neighbourSnag(of: (a.id, one.id), forward: false)?.snag, three.id, "and back round to the end")
        XCTAssertEqual(round.neighbourSnag(of: (empty.id, nil), forward: true)?.snag, three.id, "from a screen with nothing selected")
        XCTAssertEqual(round.neighbourSnag(of: (empty.id, nil), forward: false)?.snag, two.id)
        XCTAssertEqual(round.neighbourSnag(of: nil, forward: true)?.snag, one.id)
        XCTAssertNil(WalkRound(rooms: [empty]).neighbourSnag(of: nil, forward: true))
        XCTAssertEqual(round.neighbourRoom(of: c.id, forward: true), a.id)
        XCTAssertEqual(round.neighbourRoom(of: a.id, forward: false), c.id)
        XCTAssertEqual(round.neighbourRoom(of: nil, forward: true), a.id)
    }

    // MARK: H. Looking again only at what can have changed

    func testAnUnchangedPictureRefusesALookAgainBeforeAnyCall() throws {
        let path = png("shot.png", grey: 0.5)
        let print = FilePrint.of(path)
        XCTAssertNotNil(print)
        XCTAssertEqual(FilePrint.of(path), print, "stable for an unchanged file")
        let room = Room(imagePath: path, snags: [snag("Gap")], state: .done, inspectedPrint: print)
        XCTAssertEqual(LookAgain.refusal(for: room, currentPrint: FilePrint.of(path), watched: false),
                       "This picture hasn't changed since he looked. Save a new screenshot over it, or add the new one.")
        XCTAssertEqual(LookAgain.refusal(for: room, currentPrint: FilePrint.of(path), watched: true),
                       "Put this screen back up in the watched window, then click him.")
        // A new screenshot saved over it: worth a call.
        png("shot.png", grey: 0.52)
        XCTAssertNotEqual(FilePrint.of(path), print)
        XCTAssertNil(LookAgain.refusal(for: room, currentPrint: FilePrint.of(path), watched: false))
        // An older screen with no print behaves as before.
        XCTAssertNil(LookAgain.refusal(for: Room(imagePath: path, state: .done), currentPrint: print, watched: false))
        XCTAssertNil(FilePrint.of(folder.appendingPathComponent("gone.png").path))
    }

    func testALookAgainThatFindsAFixStillThereSaysWhen() {
        let seen = Date(timeIntervalSince1970: 1_800_000_000)
        var room = Room(imagePath: "/a.png", snags: [snag("Gap", claim: "Fixed"), snag("Edge")], state: .done)
        XCTAssertEqual(room.disproveClaims(among: room.snags.map(\.id), at: seen), 1)
        XCTAssertNil(room.snags[0].claim)
        XCTAssertEqual(room.snags[0].stillThere, seen)
        XCTAssertNil(room.snags[1].stillThere)
        room.snags[0].status = .fixed
        room.tidyNotes()
        XCTAssertNil(room.snags[0].stillThere, "cleared once fixed")
    }

    // MARK: I. The owner's ruling reaches the agent

    func testGetSnagsTellsTheAgentWhatTheOwnerRuledAndItClearsOnFix() {
        let seen = Date(timeIntervalSince1970: 1_800_000_000)
        let overruled = snag("Gap", overruled: "Matches the Figma", id: UUID(uuidString: "A1111111-0000-4000-8000-000000000001")!)
        let again = snag("Edge", stillThere: seen, id: UUID(uuidString: "B1111111-0000-4000-8000-000000000001")!)
        let room = Room(imagePath: "/x/a.png", snags: [overruled, again], state: .done)
        let text = call(server(JobBook(jobs: [Job(name: "Caley", round: WalkRound(rooms: [room]))])), "get_snags", ["job": "Caley"]).text
        XCTAssertTrue(text.contains("The owner says this is a snag (you queried: \"Matches the Figma\"). Fix it; don't query it again."), text)
        XCTAssertTrue(text.contains("You reported this fixed; he still saw it on \(AgentServer.seenDate(seen))."), text)

        var closed = room
        closed.snags[0].status = .fixed
        closed.snags[1].status = .notASnag
        closed.tidyNotes()
        let after = call(server(JobBook(jobs: [Job(name: "Caley", round: WalkRound(rooms: [closed]))])), "get_snags", ["job": "Caley"]).text
        XCTAssertFalse(after.contains("The owner says"))
        XCTAssertFalse(after.contains("still saw it"))
        XCTAssertNil(closed.snags[0].overruled)
    }

    func testQueryingAnOverruledSnagIsRefusedAndTheAppIgnoresIt() {
        let overruled = snag("Gap", overruled: "Matches the Figma", id: UUID(uuidString: "A1111111-0000-4000-8000-000000000001")!)
        var book = JobBook(jobs: [Job(name: "Caley", round: WalkRound(rooms: [Room(imagePath: "/x/a.png", snags: [overruled], state: .done)]))])
        let reply = call(server(book), "query_snag", ["snag": "a1111111", "reason": "Still deliberate"])
        XCTAssertTrue(reply.isError)
        XCTAssertEqual(reply.text, "The owner says this is a snag (you queried: \"Matches the Figma\"). Fix it; don't query it again.")
        XCTAssertEqual(inbox.drain(), [], "nothing reported")
        // A query that reached the inbox anyway isn't taken.
        XCTAssertEqual(book.take(Claim(snags: [overruled.id], note: "Again", kind: .query)), 0)
        XCTAssertNil(book.jobs[0].round.rooms[0].snags[0].query)
        // A fix is.
        XCTAssertEqual(book.take(Claim(snags: [overruled.id], note: "Moved it")), 1)
    }

    // MARK: J. The agents' allowance across every job

    func testTheTotalAllowanceRefusesANewJobNamePastIt() {
        var jobs = (0..<3).map { Job(name: "Job \($0)") }
        for index in jobs.indices { jobs[index].agentScreens = 40 }
        var book = JobBook(jobs: jobs)
        XCTAssertEqual(AgentWork.totalUsed(in: book), 120)
        guard case .failure(let refusal) = AgentWork.allowance(job: nil, in: book, limit: 40) else { return XCTFail("a fresh name gets nothing") }
        XCTAssertTrue(refusal.message.contains("120 screens across all jobs"), refusal.message)
        XCTAssertTrue(refusal.message.contains("\"Allow more\" on a job's snag list"))
        // Allow more on one job gives that job its allowance back.
        book.allowAgentScreens(for: book.jobs[0].id)
        XCTAssertEqual(try AgentWork.allowance(job: book.jobs[0].id, in: book, limit: 40).get(), 40)
        // Part used across jobs: the lower of the job's and the total's.
        var partly = JobBook(jobs: [Job(name: "A"), Job(name: "B")])
        partly.noteAgentScreens(35, for: partly.jobs[0].id)
        partly.noteAgentScreens(70, for: partly.jobs[1].id)
        XCTAssertEqual(try AgentWork.allowance(job: partly.jobs[0].id, in: partly, limit: 40).get(), 5)
        XCTAssertEqual(try AgentWork.allowance(job: nil, in: partly, limit: 40).get(), 15)
        guard case .failure(let perJob) = AgentWork.allowance(job: partly.jobs[1].id, in: partly, limit: 40) else { return XCTFail() }
        XCTAssertTrue(perJob.message.contains("on \"B\""))
    }

    // MARK: K. A limited capture

    func testALimitedCaptureStopsAtTheLimit() {
        var budget = CaptureBudget(limit: 5)
        XCTAssertEqual(budget.fitting([0, 900, 1800]), [0, 900, 1800])
        budget.took(3)
        XCTAssertEqual(budget.left, 2)
        XCTAssertEqual(budget.fitting([0, 900, 1800]), [0, 900], "slices past the limit aren't taken")
        budget.took(2)
        XCTAssertTrue(budget.isSpent)
        XCTAssertEqual(budget.fitting([0]), [])
        var free = CaptureBudget(limit: nil)
        free.took(400)
        XCTAssertFalse(free.isSpent)
        XCTAssertNil(free.left)
    }

    func testAPictureWrittenOffTheMainThreadIsAPNG() async throws {
        let space = CGColorSpace(name: CGColorSpace.sRGB)!
        let context = CGContext(data: nil, width: 8, height: 4, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        let image = context.makeImage()!
        let file = folder.appendingPathComponent("deep/out.png")
        try await Task.detached { try ImageFiles.writePNG(image, to: file) }.value
        XCTAssertEqual(JobSheet.pixelSize(of: file.path)?.width, 8)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: file.deletingLastPathComponent().path), ["out.png"], "no partial file left")
    }

    // MARK: L. Naming an unnamed job

    func testAnUnnamedJobIsNamedFromTheScreenshotsFolder() {
        var book = JobBook()
        let id = book.openID
        XCTAssertEqual(book.nameFromScreenshots(["/Users/x/Projects/bin-man_screens/home.png"], for: id), "bin man screens")
        XCTAssertNil(book.nameFromScreenshots(["/Users/x/Other/a.png"], for: id), "a named job keeps its name")
        XCTAssertEqual(JobSource.name(fromScreenshot: "/Users/x/Desktop/Caley Pricing.png"), "Caley Pricing", "a folder that says nothing gives the file's name")
        XCTAssertEqual(JobSource.name(fromScreenshot: "/Users/x/Downloads/my_app-home.jpeg"), "my app home")
    }

    // MARK: A. The hand-over carries the job

    func testTheHandOverCarriesHouseRulesAndAsksOnce() {
        let round = WalkRound(rooms: [Room(imagePath: "/x/a.png", snags: [snag("Gap")], state: .done)])
        let sheet = Handoff.sheet(for: round, job: "Bin Man", houseRules: "- Grey on purpose")
        XCTAssertTrue(sheet.contains("The owner says these are deliberate; don't change them:\n- Grey on purpose"))
        XCTAssertEqual(sheet.components(separatedBy: "which you left").count, 2, "asked once, by the sheet")
        XCTAssertTrue(sheet.hasSuffix("Make the smallest change that fixes each snag."))
    }

    // MARK: N. The Dock

    func testTheDockCountIsWhatWaitsOnTheOwner() {
        let book = JobBook(jobs: [
            Job(name: "A", round: WalkRound(rooms: [Room(imagePath: "/a.png", snags: [snag("1", claim: "x"), snag("2", query: "y"), snag("3")], state: .done)])),
            Job(name: "B", round: WalkRound(rooms: [Room(imagePath: "/b.png", snags: [snag("4", status: .fixed, claim: "x"), snag("5", claim: "z")], state: .done)])),
        ])
        XCTAssertEqual(book.waitingOnOwner, 3)
    }

    // MARK: B and review findings: what an agent is told

    func testAnAnswerBeforeHeFinishedSaysSoAndNamesHeldScreens() {
        let done = Room(imagePath: "/a.png", snags: [snag("Gap")], state: .done)
        let busy = Room(imagePath: "/b.png", state: .inspecting)
        var held = Room(imagePath: "/c.png")
        held.held = true
        let text = AgentWork.inspected([done, busy, held], job: "Caley", notes: [])
        XCTAssertTrue(text.hasPrefix("# Not finished: Caley\n\nHe hasn't finished: 1 of 3 screens inspected so far."), text)
        XCTAssertTrue(text.contains("1 screen is still being inspected; call get_snags for this job in a minute. Snag must be open for that"))
        XCTAssertTrue(text.contains("1 screen was stopped by the owner before he got to it"))
        XCTAssertTrue(AgentWork.inspected([done], job: "Caley", notes: []).hasPrefix("# Inspected: Caley"))
    }

    func testShortIdsInAnInspectionAreLongEnoughForTheWholeJob() {
        let a = UUID(uuidString: "A1111111-0000-4000-8000-000000000001")!, b = UUID(uuidString: "A1111111-1000-4000-8000-000000000001")!
        let failed = Room(id: a, imagePath: "/a.png", state: .failed("No."))
        let neighbour = Room(id: b, imagePath: "/b.png", state: .done)
        let text = AgentWork.inspected([failed], job: "Caley", notes: [], onJob: [failed, neighbour])
        XCTAssertFalse(text.contains("(screen id a1111111)"), text)
        XCTAssertTrue(text.contains("screen id \(ShortID.of(a, among: [a, b]))"))
    }

    func testReportedFixesArePluralisedProperly() {
        let room = Room(imagePath: "/a.png", snags: [snag("Gap"), snag("Edge")], state: .inspecting)
        let text = AgentWork.lookedAgain(job: "Caley", gone: [], still: [(room, room.snags)], unchecked: 0, notes: [])
        XCTAssertTrue(text.contains("none of the 2 reported fixes could be checked"), text)
        XCTAssertFalse(text.contains("fixs"))
    }

    func testTwoSnagsOnOneScreenAreNeverGroupedAsOne() {
        let origin = WebOrigin(url: "http://localhost:3000/", size: .phone, look: .light, slice: nil)
        let room = Room(imagePath: "/x/p.png", snags: [snag("Gap"), snag("Gap")], state: .done, web: origin)
        let text = call(server(JobBook(jobs: [Job(name: "Caley", round: WalkRound(rooms: [room]))])), "get_snags", ["job": "Caley"]).text
        XCTAssertFalse(text.contains("Same as"), text)
        XCTAssertFalse(text.contains("seen on"))
        let desktop = Room(imagePath: "/x/d.png", snags: [snag("Gap")], state: .done,
                           web: WebOrigin(url: "http://localhost:3000/", size: .desktop, look: .light, slice: nil))
        let one = Room(imagePath: "/x/q.png", snags: [snag("Gap")], state: .done, web: origin)
        XCTAssertTrue(AgentServer.groupable([(one, one.snags[0]), (desktop, desktop.snags[0])]))
        XCTAssertFalse(AgentServer.groupable([(room, room.snags[0]), (room, room.snags[1])]))
        XCTAssertFalse(AgentServer.groupable([(one, one.snags[0]), (room, room.snags[0])]), "two screens at one size and look")
    }

    func testAWorkingStatusIsOnlyStaleWellPastAnyOneCall() throws {
        XCTAssertGreaterThanOrEqual(RequestBox.staleAfter, 300)
        let box = RequestBox(folder: folder.appendingPathComponent("requests", isDirectory: true))
        let id = UUID()
        box.report(AgentStatus(.working, "Inspecting."), for: id)
        let file = box.folder.appendingPathComponent("\(id.uuidString).status.json").path
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -200)], ofItemAtPath: file)
        XCTAssertFalse(box.isStale(id), "a call of up to 180 seconds isn't taken for a stopped app")
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -400)], ofItemAtPath: file)
        XCTAssertTrue(box.isStale(id))
        box.touch([id])
        XCTAssertFalse(box.isStale(id))
    }

    // MARK: Review findings: simulators

    func testASimulatorThatDoesntAnswerIsNotTakenForNoneRunning() {
        XCTAssertThrowsError(try SimulatorCapture.running { throw SimulatorCapture.Tool.TimedOut(seconds: 20) }) { error in
            XCTAssertTrue(error.localizedDescription.contains("didn't answer within 20 seconds"))
        }
        XCTAssertEqual(try SimulatorCapture.running { throw SimulatorCapture.Failure.nothingBooted }, [])
    }

    func testAToolThatEndedAtTheDeadlineIsNotTimedOut() {
        XCTAssertFalse(SimulatorCapture.Tool.ranOut(.timedOut, stillRunning: false))
        XCTAssertTrue(SimulatorCapture.Tool.ranOut(.timedOut, stillRunning: true))
        XCTAssertFalse(SimulatorCapture.Tool.ranOut(.success, stillRunning: false))
    }

    // MARK: Review findings: saving and pictures

    func testAFailedSaveIsRecordedAndClearedByOneThatWorks() {
        // A file where the folder should be: nothing can be written inside it.
        let blocker = folder.appendingPathComponent("blocker")
        FileManager.default.createFile(atPath: blocker.path, contents: Data())
        let saver = JobSaver(store: JobStore(file: blocker.appendingPathComponent("jobs.json")), delay: 0)
        saver.schedule(JobBook())
        saver.flush()
        XCTAssertNotNil(saver.lastError)
        try? FileManager.default.removeItem(at: blocker)
        saver.schedule(JobBook())
        saver.flush()
        XCTAssertNil(saver.lastError)
    }

    func testAnnotatedPicturesComeOutTheRightWayUp() {
        // 40 wide by 20 high, marked as turned a quarter: shown 20 wide by 40 high.
        let path = png("turned.jpg", width: 40, height: 20, orientation: 6, type: "public.jpeg")
        let source = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, nil)!
        let full = AgentServer.oriented(source, edge: nil)!
        XCTAssertEqual(full.width, 20)
        XCTAssertEqual(full.height, 40)
        XCTAssertNotNil(AgentServer.annotated(path, box: Box(x: 0.1, y: 0.1, w: 0.5, h: 0.5)))
    }

    func testRulingRecordsCanBeSetBackExactly() throws {
        let gap = snag("Gap")
        let room = Room(imagePath: png("s.png"), snags: [gap], state: .done)
        try rulings.record(gap, on: room, job: "Bin Man", verdict: .notASnag, by: .owner, at: Date(timeIntervalSince1970: 5))
        let before = rulings.load()
        rulings.replace([gap.id], with: [])
        XCTAssertEqual(rulings.load(), [])
        rulings.replace([gap.id], with: before)
        XCTAssertEqual(rulings.load(), before)
    }
}
