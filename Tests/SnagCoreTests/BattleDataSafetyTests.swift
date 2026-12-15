import XCTest
@testable import SnagCore

/// A file Snag can't fully read is never lost by the next save: what couldn't be read is left out, the
/// file as it was is kept aside first, and a newer Snag's file is never saved over.
final class BattleJobFileTests: XCTestCase {
    private var folder: URL!
    private var store: JobStore!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("snag-battle-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        store = JobStore(file: folder.appendingPathComponent("jobs.json"), legacy: WalkRoundStore(file: folder.appendingPathComponent("walk-round.json")),
                         capturesFolder: folder.appendingPathComponent("captures"))
    }

    override func tearDownWithError() throws {
        try? FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: store.file.path)
        try? FileManager.default.removeItem(at: folder)
    }

    private let goodID = UUID(uuidString: "11111111-1111-1111-1111-111111111111")!
    private let roomID = UUID(uuidString: "22222222-2222-2222-2222-222222222222")!

    private func goodJob(rooms: String? = nil) -> String {
        let rooms = rooms ?? #"[{"id":"\#(roomID.uuidString)","imagePath":"/s/a.png","state":{"done":{}},"snags":[{"title":"Gap","detail":"Too wide","severity":"major","box":{"x":0,"y":0,"w":0.1,"h":0.1},"status":"open"}]}]"#
        return #"{"id":"\#(goodID.uuidString)","name":"Good","source":"app:Good","houseRules":"Grey on purpose","round":{"startedAt":0,"rooms":\#(rooms)}}"#
    }

    private func write(_ json: String) throws -> Data {
        let data = Data(json.utf8)
        try data.write(to: store.file)
        return data
    }

    private func asideFiles() throws -> [URL] {
        try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
            .filter { $0.lastPathComponent.hasPrefix("jobs ") }
    }

    /// Restored, then saved as the app would: the original must already be kept aside, byte for byte.
    private func restoreAndSave(_ original: Data, file: StaticString = #filePath, line: UInt = #line) throws -> JobStore.Restored {
        let restored = store.restore { _ in true }
        let aside = try XCTUnwrap(restored.keptAside, "kept aside before any save", file: file, line: line)
        XCTAssertTrue(restored.partlyRead, file: file, line: line)
        XCTAssertNil(restored.readOnly, file: file, line: line)
        XCTAssertEqual(try Data(contentsOf: aside), original, "the copy is the file as it was", file: file, line: line)
        let saver = JobSaver(store: store, delay: 0)
        saver.schedule(restored.book)
        saver.flush()
        XCTAssertEqual(try Data(contentsOf: aside), original, "the save didn't touch the copy", file: file, line: line)
        return restored
    }

    func testAWronglyShapedJobsListIsKeptAsideBeforeAnySave() throws {
        let original = try write(#"{"version":1,"openID":"\#(goodID.uuidString)","jobs":{"oops":true}}"#)
        let restored = try restoreAndSave(original)
        XCTAssertTrue(restored.book.open.isBlank, "nothing readable to keep, so a blank job")
    }

    func testOneWronglyShapedJobLeavesTheOthersAndACopyOfTheWhole() throws {
        let original = try write(#"{"openID":"\#(goodID.uuidString)","jobs":[17,\#(goodJob()),{"name":["not","a","name"],"round":"nope"}]}"#)
        let restored = try restoreAndSave(original)
        let good = try XCTUnwrap(restored.book.job(goodID))
        XCTAssertEqual(good.name, "Good")
        XCTAssertEqual(good.houseRules, "Grey on purpose")
        XCTAssertEqual(good.round.rooms.first?.snags.first?.title, "Gap")
        // Read back from what was saved: the good job survived the save.
        XCTAssertEqual(store.restore { _ in true }.book.job(goodID)?.round.rooms.count, 1)
    }

    func testOneWronglyShapedRoomLeavesItsJobAndTheOtherRooms() throws {
        let rooms = #"[{"id":"\#(roomID.uuidString)","imagePath":"/s/a.png","state":{"done":{}},"snags":[]},{"imagePath":42},{"imagePath":"/s/c.png","snags":"lots"}]"#
        let original = try write(#"{"openID":"\#(goodID.uuidString)","jobs":[\#(goodJob(rooms: rooms))]}"#)
        let restored = try restoreAndSave(original)
        let good = try XCTUnwrap(restored.book.job(goodID))
        XCTAssertEqual(good.round.rooms.map(\.imagePath), ["/s/a.png", "/s/c.png"], "the bad room is left out; one with bad snags keeps its place")
        XCTAssertEqual(good.name, "Good")
    }

    func testAJobWhoseRoundCantBeReadIsKeptAside() throws {
        let original = try write(#"{"openID":"\#(goodID.uuidString)","jobs":[{"id":"\#(goodID.uuidString)","name":"Good","round":"gone wrong"}]}"#)
        let restored = try restoreAndSave(original)
        XCTAssertEqual(restored.book.job(goodID)?.name, "Good")
    }

    func testAnUnknownValueInASnagCountsAsALoss() throws {
        let rooms = #"[{"imagePath":"/s/a.png","state":{"done":{}},"snags":[{"title":"Gap","severity":"catastrophic","box":{"x":0,"y":0,"w":0.1,"h":0.1}}]}]"#
        let original = try write(#"{"version":1,"openID":"\#(goodID.uuidString)","jobs":[\#(goodJob(rooms: rooms))]}"#)
        let restored = try restoreAndSave(original)
        XCTAssertEqual(restored.book.job(goodID)?.round.rooms.first?.snags.first?.severity, .minor)
    }

    func testACleanFileIsNotKeptAsideAndAnOldOneWithNoVersionStillLoads() throws {
        _ = try write(#"{"openID":"\#(goodID.uuidString)","jobs":[\#(goodJob())]}"#)
        let restored = store.restore { _ in true }
        XCTAssertNil(restored.keptAside)
        XCTAssertFalse(restored.partlyRead)
        XCTAssertNil(restored.readOnly)
        XCTAssertEqual(restored.book.job(goodID)?.round.rooms.first?.snags.count, 1)
        XCTAssertEqual(try asideFiles(), [])
    }

    func testTheSavedFileSaysItsVersionAndReadsBackWhole() throws {
        var book = JobBook()
        book.open(source: "app:A", name: "A")
        book.open.round.rooms = [Room(imagePath: "/s/a.png", snags: [Snag(title: "T", detail: "D", severity: .major, box: Box(x: 0, y: 0, w: 1, h: 1))], state: .done)]
        store.save(book)
        let data = try Data(contentsOf: store.file)
        XCTAssertEqual(JobBook.version(of: data), JobBook.schemaVersion)
        let restored = store.restore { _ in true }
        XCTAssertEqual(restored.book, book)
        XCTAssertNil(restored.keptAside, "Snag's own file loses nothing when read back")
    }

    func testANewerSnagsFileIsReadButNeverSavedOver() throws {
        let original = try write(#"{"version":99,"openID":"\#(goodID.uuidString)","jobs":[\#(goodJob())],"somethingNew":{"a":1}}"#)
        let restored = store.restore { _ in true }
        XCTAssertEqual(restored.readOnly, .newer(99))
        XCTAssertEqual(restored.book.job(goodID)?.name, "Good", "what it can read is shown")
        let saver = JobSaver(store: store, delay: 0)
        saver.blocked = restored.readOnly != nil
        var changed = restored.book
        changed.openNew()
        saver.schedule(changed)
        saver.flush()
        XCTAssertEqual(saver.writes, 0)
        XCTAssertEqual(try Data(contentsOf: store.file), original, "the newer file is untouched")
        XCTAssertEqual(try asideFiles(), [], "and not moved: the newer Snag will look for it there")
    }

    func testANewerSnagsFileInAShapeThisSnagDoesntKnowStaysPut() throws {
        let original = try write(#"{"version":7,"jobs":"a shape this Snag doesn't know","openID":5}"#)
        // Read as far as it can: an unknown shape of `jobs` gives none.
        let restored = store.restore { _ in true }
        XCTAssertEqual(restored.readOnly, .newer(7))
        XCTAssertEqual(try Data(contentsOf: store.file), original)
        XCTAssertEqual(try asideFiles(), [])
    }

    func testAFileThatIsThereButCantBeReadIsNeverSavedOver() throws {
        let original = try write(#"{"openID":"\#(goodID.uuidString)","jobs":[\#(goodJob())]}"#)
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: store.file.path)
        let restored = store.restore { _ in true }
        XCTAssertEqual(restored.readOnly, .cantKeepAside)
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: store.file.path)
        XCTAssertEqual(try Data(contentsOf: store.file), original)
    }

    func testAnUnreadableFileIsMovedAsideWholeAndKeptCopiesNeverOverwriteEachOther() throws {
        var kept: [URL] = []
        for junk in ["not json", "[1,2,3]", "\"hello\""] {
            let original = try write(junk)
            let restored = store.restore()
            let aside = try XCTUnwrap(restored.keptAside, junk)
            XCTAssertFalse(restored.partlyRead)
            XCTAssertEqual(try Data(contentsOf: aside), original)
            kept.append(aside)
        }
        XCTAssertEqual(Set(kept).count, 3, "three in the same second, three names")
        for (aside, junk) in zip(kept, ["not json", "[1,2,3]", "\"hello\""]) {
            XCTAssertEqual(try String(contentsOf: aside, encoding: .utf8), junk)
        }
    }

    func testAMissingScreenshotKeepsItsRoomAndSnagsThroughLoadAndSave() throws {
        var book = JobBook()
        book.open(source: "app:A", name: "A")
        let snag = Snag(title: "Gap", detail: "Wide", severity: .major, box: Box(x: 0, y: 0, w: 1, h: 1))
        book.open.round.rooms = [Room(imagePath: "/Volumes/Gone/a.png", snags: [snag], state: .done), Room(imagePath: "/here.png", state: .done)]
        store.save(book)
        let restored = store.restore { $0 == "/here.png" }
        XCTAssertEqual(restored.missing, ["/Volumes/Gone/a.png"])
        XCTAssertNil(restored.keptAside, "a missing screenshot isn't a damaged file")
        let saver = JobSaver(store: store, delay: 0)
        saver.schedule(restored.book)
        saver.flush()
        let again = store.restore { $0 == "/here.png" }
        let rooms = try XCTUnwrap(again.book.jobs.first { $0.name == "A" }).round.rooms
        XCTAssertEqual(rooms.map(\.imagePath), ["/Volumes/Gone/a.png", "/here.png"])
        XCTAssertEqual(rooms[0].snags, [snag])
        XCTAssertEqual(rooms[0].state, .done)
    }

    func testDecodingWithoutAReportStillForgives() throws {
        let json = #"{"imagePath":"/s/a.png","snags":[{"title":"x"},{"title":"y","box":{"x":0,"y":0,"w":1,"h":1}}]}"#
        let room = try JSONDecoder().decode(Room.self, from: Data(json.utf8))
        XCTAssertEqual(room.snags.map(\.title), ["y"])
        let report = LoadReport()
        _ = try report.decoder().decode(Room.self, from: Data(json.utf8))
        XCTAssertEqual(report.notes.count, 1)
        XCTAssertTrue(report.notes[0].hasPrefix("snags.0"), report.notes[0])
    }
}

/// Saving off the main thread: changes close together go in one write, in order, and a flush makes the
/// last one before it returns.
final class BattleJobSaverTests: XCTestCase {
    private func scratchStore() throws -> (JobStore, URL) {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("snag-saver-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        return (JobStore(file: folder.appendingPathComponent("jobs.json"), legacy: WalkRoundStore(file: folder.appendingPathComponent("walk-round.json"))), folder)
    }

    func testManyChangesTogetherAreOneWriteOfTheLast() throws {
        let (store, _) = try scratchStore()
        let saver = JobSaver(store: store, delay: 0.2)
        var book = JobBook()
        for n in 1...20 {
            book.rename(book.openID, to: "Job \(n)")
            saver.schedule(book)
        }
        XCTAssertEqual(saver.writes, 0, "nothing written on the spot")
        let written = expectation(description: "written")
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.6) { written.fulfill() }
        wait(for: [written], timeout: 2)
        XCTAssertEqual(saver.writes, 1)
        XCTAssertEqual(store.restore { _ in true }.book.open.name, "Job 20")
    }

    func testFlushWritesAtOnceAndNothingIsLeftToWriteAfter() throws {
        let (store, _) = try scratchStore()
        let saver = JobSaver(store: store, delay: 10)
        var book = JobBook()
        book.rename(book.openID, to: "Last change")
        saver.schedule(book)
        XCTAssertTrue(saver.hasPending)
        saver.flush()
        XCTAssertFalse(saver.hasPending)
        XCTAssertEqual(saver.writes, 1)
        XCTAssertEqual(store.restore { _ in true }.book.open.name, "Last change")
        saver.flush()
        XCTAssertEqual(saver.writes, 1, "nothing pending: no write")
    }

    func testAnAwaitedFlushIsOnDiskWhenItReturns() async throws {
        let (store, _) = try scratchStore()
        let saver = JobSaver(store: store, delay: 10)
        var book = JobBook()
        book.rename(book.openID, to: "Done")
        saver.schedule(book)
        await saver.flushed()
        XCTAssertEqual(saver.writes, 1)
        XCTAssertEqual(AgentServerReader.name(store), "Done")
    }

    func testWritesStayInOrder() throws {
        let (store, _) = try scratchStore()
        let saver = JobSaver(store: store, delay: 0)
        var book = JobBook()
        for n in 1...50 {
            book.rename(book.openID, to: "Job \(n)")
            saver.schedule(book)
            if n % 7 == 0 { saver.flush() }
        }
        saver.flush()
        XCTAssertEqual(store.restore { _ in true }.book.open.name, "Job 50")
    }

    func testABlockedSaverWritesNothing() throws {
        let (store, _) = try scratchStore()
        // A long delay, so the first write can't happen before it is blocked.
        let saver = JobSaver(store: store, delay: 60)
        saver.schedule(JobBook())
        saver.blocked = true
        saver.schedule(JobBook())
        saver.flush()
        XCTAssertEqual(saver.writes, 0)
        XCTAssertFalse(FileManager.default.fileExists(atPath: store.file.path))
    }
}

/// Reads the file the way the MCP server does, without touching it.
private enum AgentServerReader {
    static func name(_ store: JobStore) -> String? {
        (try? Data(contentsOf: store.file)).flatMap { try? JSONDecoder().decode(JobBook.self, from: $0) }?.open.name
    }
}

/// The "not a snag" list and the rulings: one bad entry never takes the rest with it.
final class BattleListFileTests: XCTestCase {
    private var folder: URL!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("snag-lists-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: folder) }

    private func kept(_ prefix: String, in dir: URL) throws -> [URL] {
        try FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil).filter { $0.lastPathComponent.hasPrefix(prefix + " ") }
    }

    private let snag = Snag(title: "New one", detail: "Fresh", severity: .minor, box: Box(x: 0, y: 0, w: 1, h: 1))

    func testANotASnagListWithOneBadEntryKeepsTheOthersAfterAnAdd() throws {
        let file = folder.appendingPathComponent("not-snags.json")
        let job = UUID()
        let original = Data(#"[{"line":"Kept one","jobID":"\#(job.uuidString)","job":"A"},{"line":17},"Old words only",{"line":"Kept two"}]"#.utf8)
        try original.write(to: file)
        let store = NotSnagStore(file: file)
        XCTAssertEqual(store.load(), ["Kept one", "Old words only", "Kept two"])
        try store.add(snag, jobID: job, job: "A")
        XCTAssertEqual(store.load(), ["Kept one", "Old words only", "Kept two", "New one: Fresh"])
        XCTAssertEqual(store.lines(forJob: job), ["Kept one", "New one: Fresh"])
        let copies = try kept("not-snags", in: folder)
        XCTAssertEqual(copies.count, 1, "the file as it was, with the bad entry, is kept aside")
        XCTAssertEqual(try Data(contentsOf: copies[0]), original)
        try store.add(Snag(title: "Another", detail: "", severity: .minor, box: Box(x: 0, y: 0, w: 1, h: 1)))
        XCTAssertEqual(try kept("not-snags", in: folder).count, 1, "clean now: no more copies")
    }

    func testANotASnagFileThatIsNoListIsMovedAsideNotSavedOver() throws {
        let file = folder.appendingPathComponent("not-snags.json")
        let original = Data(#"{"line":"a whole object"}"#.utf8)
        try original.write(to: file)
        let store = NotSnagStore(file: file)
        XCTAssertEqual(store.load(), [])
        try store.add(snag)
        XCTAssertEqual(store.load(), ["New one: Fresh"])
        let copies = try kept("not-snags", in: folder)
        XCTAssertEqual(copies.count, 1)
        XCTAssertEqual(try Data(contentsOf: copies[0]), original)
    }

    func testSeveralDismissalsGoInOneWrite() throws {
        let store = NotSnagStore(file: folder.appendingPathComponent("not-snags.json"))
        let job = UUID()
        let snags = (1...3).map { Snag(title: "S\($0)", detail: "", severity: .minor, box: Box(x: 0, y: 0, w: 1, h: 1)) }
        try store.add(snags.map { ($0, job, "A") } + [(snags[0], job, "A")])
        XCTAssertEqual(store.lines(forJob: job), ["S1: ", "S2: ", "S3: "], "and no repeats")
    }

    private func screenshot(_ name: String) throws -> Room {
        let path = folder.appendingPathComponent(name)
        try Data([0x89, 0x50, 0x4E, 0x47]).write(to: path)
        return Room(imagePath: path.path, screen: "Phone", state: .done)
    }

    func testARulingsFileWithOneBadEntryKeepsTheOthersAfterAnAdd() throws {
        let store = RulingStore(folder: folder.appendingPathComponent("rulings", isDirectory: true))
        let room = try screenshot("a.png")
        let first = Snag(title: "First", detail: "", severity: .minor, box: Box(x: 0, y: 0, w: 1, h: 1))
        try store.record(first, on: room, job: "A", verdict: .real, by: .owner)
        // Spoil it by hand: one ruling that can't be read, between good ones.
        var text = try String(contentsOf: store.file, encoding: .utf8)
        text = text.replacingOccurrences(of: "[\n  {", with: "[\n  {\"verdict\": \"perhaps\"},\n  {")
        try Data(text.utf8).write(to: store.file)
        let original = try Data(contentsOf: store.file)
        XCTAssertEqual(store.load().map(\.title), ["First"])

        try store.record(snag, on: room, job: "A", verdict: .notASnag, by: .owner)
        XCTAssertEqual(store.load().map(\.title), ["First", "New one"])
        let copies = try kept("rulings", in: store.folder)
        XCTAssertEqual(copies.count, 1)
        XCTAssertEqual(try Data(contentsOf: copies[0]), original)
    }

    func testARulingsFileThatIsNoListIsMovedAsideNotSavedOver() throws {
        let store = RulingStore(folder: folder.appendingPathComponent("rulings", isDirectory: true))
        try FileManager.default.createDirectory(at: store.folder, withIntermediateDirectories: true)
        let original = Data("{ broken".utf8)
        try original.write(to: store.file)
        try store.record(snag, on: try screenshot("b.png"), job: "B", verdict: .real, by: .owner)
        XCTAssertEqual(store.load().map(\.title), ["New one"])
        let copies = try kept("rulings", in: store.folder)
        XCTAssertEqual(copies.count, 1)
        XCTAssertEqual(try Data(contentsOf: copies[0]), original)
    }

    func testABatchOfRulingsIsOneWriteAndSkipsAScreenshotThatHasGone() throws {
        let store = RulingStore(folder: folder.appendingPathComponent("rulings", isDirectory: true))
        let room = try screenshot("c.png")
        let gone = Room(imagePath: folder.appendingPathComponent("gone.png").path, state: .done)
        let snags = (1...3).map { Snag(title: "S\($0)", detail: "", severity: .minor, box: Box(x: 0, y: 0, w: 1, h: 1)) }
        let kept = try store.record([
            .init(snags[0], on: room, job: "C", verdict: .real, by: .owner),
            .init(snags[1], on: gone, job: "C", verdict: .real, by: .owner),
            .init(snags[2], on: room, job: "C", verdict: .notASnag, by: .lookAgain),
            .init(snags[0], on: room, job: "C", verdict: .notASnag, by: .owner),
        ])
        XCTAssertEqual(kept, 3)
        let all = store.load()
        XCTAssertEqual(all.map(\.title), ["S1", "S3"], "one record a snag, the later decision kept")
        XCTAssertEqual(all.first?.verdict, .notASnag)
        XCTAssertEqual(try store.record([]), 0)
    }
}

/// One copy of Snag at a time on one support folder.
final class BattleInstanceLockTests: XCTestCase {
    private func scratch() throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("snag-lock-\(UUID().uuidString)", isDirectory: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        return folder
    }

    func testASecondCopyOnTheSameFolderIsTurnedAwayAndToldWhoHasIt() throws {
        let folder = try scratch()
        guard case .acquired(let first) = InstanceLock.acquire(in: folder, pid: 4242) else { return XCTFail("first copy gets it") }
        guard case .held(let by) = InstanceLock.acquire(in: folder) else { return XCTFail("second copy doesn't") }
        XCTAssertEqual(by, 4242)
        first.release()
        guard case .acquired(let next) = InstanceLock.acquire(in: folder) else { return XCTFail("free once let go") }
        next.release()
    }

    func testATestLaunchsOwnFolderHasItsOwnLock() throws {
        guard case .acquired(let owner) = InstanceLock.acquire(in: try scratch()) else { return XCTFail() }
        guard case .acquired(let test) = InstanceLock.acquire(in: try scratch()) else { return XCTFail("another folder, another lock") }
        owner.release(); test.release()
    }

    func testACopyThatIsQuittingIsWaitedForAndOneThatStaysIsNot() throws {
        let folder = try scratch()
        guard case .acquired(let first) = InstanceLock.acquire(in: folder) else { return XCTFail() }
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.3) { first.release() }
        let started = Date()
        guard case .acquired(let second) = InstanceLock.acquire(in: folder, wait: 3) else { return XCTFail("taken over once the first lets go") }
        XCTAssertLessThan(Date().timeIntervalSince(started), 2)
        let tried = Date()
        guard case .held = InstanceLock.acquire(in: folder, wait: 0.3) else { return XCTFail() }
        XCTAssertGreaterThanOrEqual(Date().timeIntervalSince(tried), 0.25, "it did wait")
        second.release()
    }

    func testTheLockGoesWithItsHolder() throws {
        let folder = try scratch()
        do {
            guard case .acquired(let lock) = InstanceLock.acquire(in: folder) else { return XCTFail() }
            _ = lock
        }
        guard case .acquired(let again) = InstanceLock.acquire(in: folder) else { return XCTFail("released when the holder goes") }
        again.release()
    }
}

/// `simctl` calls: a time limit, and both outputs read so a chatty one can't stall.
final class BattleSimulatorToolTests: XCTestCase {
    func testACallThatHangsIsStoppedAtTheLimitWithAPlainError() {
        let started = Date()
        XCTAssertThrowsError(try SimulatorCapture.Tool.run(URL(fileURLWithPath: "/bin/sleep"), ["30"], timeLimit: 0.5)) { error in
            XCTAssertEqual(error as? SimulatorCapture.Tool.TimedOut, SimulatorCapture.Tool.TimedOut(seconds: 0.5))
            XCTAssertTrue(error.localizedDescription.contains("didn't answer"), error.localizedDescription)
        }
        XCTAssertLessThan(Date().timeIntervalSince(started), 5)
    }

    func testLotsOnStandardErrorDoesNotStallIt() throws {
        let data = try SimulatorCapture.Tool.run(URL(fileURLWithPath: "/bin/sh"),
                                                 ["-c", "head -c 300000 /dev/zero | tr '\\0' e >&2; echo done"], timeLimit: 10)
        XCTAssertEqual(String(decoding: data, as: UTF8.self), "done\n")
    }

    func testAFailureCarriesWhatItSaid() {
        XCTAssertThrowsError(try SimulatorCapture.Tool.run(URL(fileURLWithPath: "/bin/sh"), ["-c", "echo nope >&2; exit 3"], timeLimit: 5)) { error in
            XCTAssertEqual(error as? SimulatorCapture.Tool.Failed, SimulatorCapture.Tool.Failed(status: 3, errors: "nope\n"))
        }
    }

    func testKeptAsideNamesNeverRepeat() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("snag-names-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("jobs.json")
        try Data("x".utf8).write(to: file)
        let now = Date(timeIntervalSince1970: 0)
        let first = KeptAside.name(for: file, label: "as it was", now: now)
        try Data().write(to: first)
        let second = KeptAside.name(for: file, label: "as it was", now: now)
        XCTAssertNotEqual(first, second)
        XCTAssertEqual(second.lastPathComponent, "jobs as it was 1970-01-01T00-00-00Z 2.json")
    }
}
