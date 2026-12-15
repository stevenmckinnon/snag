import XCTest
import ImageIO
@testable import SnagCore

/// The real-world paths: drops, saved walk-rounds, hand-over, re-check, failures and settings.
final class ModelHardeningTests: XCTestCase {
    private var scratch: URL!

    override func setUpWithError() throws {
        scratch = FileManager.default.temporaryDirectory.appendingPathComponent("snag-hardening-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: scratch)
    }

    private func touch(_ relative: String) throws -> URL {
        let url = scratch.appendingPathComponent(relative)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data([0]).write(to: url)
        return url
    }

    private func snag(_ title: String, status: SnagStatus = .open) -> Snag {
        Snag(title: title, detail: "d", severity: .minor, box: Box(x: 0, y: 0, w: 0.1, h: 0.1), status: status)
    }

    // MARK: Drag and drop

    func testAFolderIsSearchedThroughWithoutHiddenFilesAndCountsWhatIsntAScreenshot() throws {
        _ = try touch("shots/b10.png")
        _ = try touch("shots/b2.PNG")
        _ = try touch("shots/notes.txt")
        _ = try touch("shots/.hidden.png")
        _ = try touch("shots/ipad/a.heic")
        _ = try touch("shots/ipad/deeper/z.jpeg")
        let loose = try touch("loose.pdf")
        let intake = ImageFiles.gather(from: [scratch.appendingPathComponent("shots"), loose])
        XCTAssertEqual(intake.images.map(\.lastPathComponent), ["b2.PNG", "b10.png", "a.heic", "z.jpeg"])
        XCTAssertEqual(intake.notImages, 2)
        XCTAssertFalse(intake.stoppedEarly)
    }

    func testAHugeFolderStopsAtTheFileLimit() throws {
        for n in 0..<30 { _ = try touch("big/\(n).png") }
        let intake = ImageFiles.gather(from: [scratch.appendingPathComponent("big")], maxFiles: 10)
        XCTAssertEqual(intake.images.count, 10)
        XCTAssertTrue(intake.stoppedEarly)
    }

    func testTheSameScreenshotIsNeverAddedTwiceWhateverItsPathLooksLike() throws {
        let real = try touch("shots/home.png")
        let link = scratch.appendingPathComponent("link.png")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: real)
        let hard = scratch.appendingPathComponent("hard.png")
        try FileManager.default.linkItem(at: real, to: hard)
        let dotted = URL(fileURLWithPath: scratch.path + "/shots/../shots/./home.png")
        let other = try touch("shots/search.png")

        let round = WalkRound(rooms: [Room(imagePath: real.path)])
        let plan = round.plan(adding: ImageFiles.Intake(images: [link, hard, dotted, other, other]))
        XCTAssertEqual(plan.paths, [other.path])
        XCTAssertEqual(plan.duplicates, 4)
        XCTAssertEqual(plan.message, "Added 1 screenshot. Left out 4 screenshots already on the walk-round.")
    }

    func testABigDropIsAddedAFewAtATimeAndSaysSo() {
        let urls = (1...7).map { URL(fileURLWithPath: "/nowhere/\($0).png") }
        let plan = WalkRound().plan(adding: ImageFiles.Intake(images: urls, notImages: 2), limit: 3, keys: { [$0] })
        XCTAssertEqual(plan.paths, ["/nowhere/1.png", "/nowhere/2.png", "/nowhere/3.png"])
        XCTAssertEqual(plan.overLimit, 4)
        XCTAssertEqual(plan.message, "Added the first 3 of 7 screenshots: he takes 3 in one go (change it in Settings). Add the same files again for the next 3. Left out 2 files that aren't screenshots.")

        // Adding the same again takes the next three.
        let after = WalkRound(rooms: plan.paths.map { Room(imagePath: $0) })
        XCTAssertEqual(after.plan(adding: ImageFiles.Intake(images: urls), limit: 3, keys: { [$0] }).paths.first, "/nowhere/4.png")
        XCTAssertEqual(WalkRound().plan(adding: ImageFiles.Intake(images: urls), limit: 0, keys: { [$0] }).paths.count, 1, "a limit of 0 still adds one")
    }

    func testWhatsLeftOutIsSaidPlainly() {
        func message(_ intake: ImageFiles.Intake, existing: [String] = []) -> String? {
            WalkRound(rooms: existing.map { Room(imagePath: $0) }).plan(adding: intake, keys: { [$0] }).message
        }
        let a = URL(fileURLWithPath: "/s/a.png")
        XCTAssertNil(message(ImageFiles.Intake(images: [a])), "nothing to say when everything went on")
        XCTAssertEqual(message(ImageFiles.Intake(notImages: 3)), "Nothing added: no screenshots there. Snag takes PNG, JPEG, HEIC, WebP, GIF and TIFF files.")
        XCTAssertEqual(message(ImageFiles.Intake()), "Nothing added: there are no screenshots there.")
        XCTAssertEqual(message(ImageFiles.Intake(images: [a]), existing: ["/s/a.png"]), "Nothing added: that screenshot is already on the walk-round.")
        XCTAssertEqual(message(ImageFiles.Intake(images: [a], notImages: 1), existing: ["/s/a.png"]),
                       "Nothing added. Left out 1 screenshot already on the walk-round and 1 file that isn't a screenshot.")
    }

    // MARK: The saved walk-round

    private var store: WalkRoundStore { WalkRoundStore(file: scratch.appendingPathComponent("walk-round.json")) }

    func testAWalkRoundSurvivesARelaunchWithItsDecisionsAndSignOff() {
        let signed = Date(timeIntervalSince1970: 1_000)
        let round = WalkRound(rooms: [
            Room(imagePath: "/s/a.png", screen: "Home", snags: [snag("Gap", status: .fixed), snag("Logo", status: .notASnag)], state: .done),
            Room(imagePath: "/s/b.png", state: .failed("Claude Code isn't signed in.")),
        ], signedOffAt: signed)
        store.save(round)
        let back = store.load { _ in true }
        XCTAssertEqual(back, round)
        XCTAssertEqual(back?.signedOffAt, signed)
    }

    func testSignOffStopsCountingOnceSomethingReopensOrIsAdded() {
        var round = WalkRound(rooms: [Room(imagePath: "/a.png", snags: [snag("Gap", status: .fixed)], state: .done)], signedOffAt: Date())
        XCTAssertTrue(round.isSignedOff)
        round.rooms[0].snags[0].status = .open
        XCTAssertFalse(round.isSignedOff)
        round.rooms[0].snags[0].status = .fixed
        round.rooms.append(Room(imagePath: "/b.png"))
        XCTAssertFalse(round.isSignedOff)
        XCTAssertFalse(WalkRound(rooms: [Room(imagePath: "/a.png", state: .done)]).isSignedOff, "never signed off")
    }

    func testAnOlderWalkRoundFileStillOpens() throws {
        // Saved before sign-off was kept and before screens had names.
        let old = """
        {"startedAt":700000000,"rooms":[{"id":"8D2C3C36-6F4A-4C2B-9C59-3A1B2D3E4F50","imagePath":"/s/a.png","snags":[
          {"id":"1D2C3C36-6F4A-4C2B-9C59-3A1B2D3E4F50","title":"Gap","detail":"Wide.","severity":"major","box":{"x":0.1,"y":0.2,"w":0.3,"h":0.4},"status":"open"}],
          "state":{"done":{}}}]}
        """
        try Data(old.utf8).write(to: store.file)
        let back = try XCTUnwrap(store.load { _ in true })
        XCTAssertNil(back.signedOffAt)
        XCTAssertNil(back.rooms[0].screen)
        XCTAssertEqual(back.rooms[0].state, .done)
        XCTAssertEqual(back.rooms[0].openSnags.map(\.title), ["Gap"])
    }

    func testANewerWalkRoundFileKeepsWhatItCanRead() throws {
        // A future Snag: a new severity, a new state, a room this one can't read at all, extra fields.
        let newer = """
        {"startedAt":700000000,"version":3,"rooms":[
          {"imagePath":"/s/a.png","state":{"queued":{}},"snags":[
            {"title":"Gap","severity":"cosmetic","box":{"x":0,"y":0,"w":0.1,"h":0.1},"status":"deferred","tags":["x"]},
            {"title":"No box"}]},
          {"broken":true},
          {"id":"8D2C3C36-6F4A-4C2B-9C59-3A1B2D3E4F50","imagePath":"/s/b.png","snags":[],"state":{"done":{}}}]}
        """
        try Data(newer.utf8).write(to: store.file)
        let restored = store.restore { _ in true }
        let back = try XCTUnwrap(restored.round)
        XCTAssertNil(restored.keptAside)
        XCTAssertEqual(back.rooms.map(\.imagePath), ["/s/a.png", "/s/b.png"])
        XCTAssertEqual(back.rooms[0].state, .failed(WalkRoundStore.interrupted), "an unknown state comes back as not inspected")
        XCTAssertEqual(back.rooms[0].snags.count, 1)
        XCTAssertEqual(back.rooms[0].snags[0].severity, .minor)
        XCTAssertEqual(back.rooms[0].snags[0].status, .open)
        XCTAssertEqual(back.rooms[1].state, .done)
    }

    func testADamagedWalkRoundFileStartsCleanAndIsKeptAside() throws {
        for junk in ["{\"rooms\": [", "[]", "\"hello\"", "", "{\"rooms\":[{\"nope\":1}]}"] {
            try Data(junk.utf8).write(to: store.file)
            let restored = store.restore { _ in true }
            XCTAssertNil(restored.round, junk)
            let aside = try XCTUnwrap(restored.keptAside, junk)
            XCTAssertEqual(try Data(contentsOf: aside), Data(junk.utf8), "the damaged file is moved, not destroyed")
            XCTAssertFalse(FileManager.default.fileExists(atPath: store.file.path))
            try FileManager.default.removeItem(at: aside)
        }
        XCTAssertEqual(store.restore(), WalkRoundStore.Restored(), "no file: nothing to come back to")
    }

    func testScreenshotsThatHaveGoneAreListedAndKept() {
        store.save(WalkRound(rooms: [Room(imagePath: "/kept.png", state: .done), Room(imagePath: "/gone 1.png"), Room(imagePath: "/gone 2.png")]))
        let restored = store.restore { $0 == "/kept.png" }
        XCTAssertEqual(restored.round?.rooms.map(\.imagePath), ["/kept.png", "/gone 1.png", "/gone 2.png"])
        XCTAssertEqual(restored.missing, ["/gone 1.png", "/gone 2.png"])

        let allGone = store.restore { _ in false }
        XCTAssertEqual(allGone.round?.rooms.count, 3, "screens whose screenshots aren't there just now are kept")
        XCTAssertEqual(allGone.missing.count, 3)
        XCTAssertNil(allGone.keptAside, "gone screenshots aren't a damaged file")
    }

    // MARK: Hand to Claude Code

    private let awkwardProject = "My App's \"main\" $HOME `id` ünïcødé\nline"

    func testTheHandOverScriptSurvivesAwkwardPathsAndSnagText() throws {
        let project = scratch.appendingPathComponent(awkwardProject, isDirectory: true)
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
        let tools = scratch.appendingPathComponent("stub bin", isDirectory: true)
        try FileManager.default.createDirectory(at: tools, withIntermediateDirectories: true)
        let record = scratch.appendingPathComponent("record")
        try FileManager.default.createDirectory(at: record, withIntermediateDirectories: true)
        // Stands in for Claude Code: writes down where it ran and the message it was given.
        let stub = tools.appendingPathComponent("claude")
        try """
        #!/bin/sh
        pwd > '\(record.path)/cwd'
        printf '%s' "$#" > '\(record.path)/argc'
        printf '%s' "$1" > '\(record.path)/arg'
        """.write(to: stub, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: stub.path)

        let hostile = Snag(title: "Gap $(touch \(scratch.path)/pwned) `touch \(scratch.path)/pwned2`",
                           detail: "It's \"wide\"; rm -rf ~ \n'; touch \(scratch.path)/pwned3 #\\", severity: .major,
                           box: Box(x: 0, y: 0, w: 0.5, h: 0.5))
        let round = WalkRound(rooms: [Room(imagePath: project.appendingPathComponent("shot one.png").path, snags: [hostile], state: .done)])
        let support = scratch.appendingPathComponent("Application Support/Snag é", isDirectory: true)
        let command = try Handoff.prepare(round: round, projectFolder: project.path, claude: stub.path, in: support)

        XCTAssertEqual(try run(command), 0)
        XCTAssertEqual(try String(contentsOf: record.appendingPathComponent("argc"), encoding: .utf8), "1")
        XCTAssertEqual(try String(contentsOf: record.appendingPathComponent("arg"), encoding: .utf8),
                       Handoff.sheet(for: round).trimmingCharacters(in: .newlines), "the sheet arrives as one argument, word for word")
        let cwd = try String(contentsOf: record.appendingPathComponent("cwd"), encoding: .utf8).dropLast()
        XCTAssertEqual(URL(fileURLWithPath: String(cwd)).resolvingSymlinksInPath().path, project.resolvingSymlinksInPath().path)
        for name in ["pwned", "pwned2", "pwned3"] {
            XCTAssertFalse(FileManager.default.fileExists(atPath: scratch.appendingPathComponent(name).path), "snag text ran as a command")
        }
    }

    func testTheHandOverSaysPlainlyWhenTheProjectOrClaudeIsMissing() throws {
        let project = scratch.appendingPathComponent("project", isDirectory: true)
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
        let round = WalkRound(rooms: [Room(imagePath: "/s/a.png", snags: [snag("Gap")], state: .done)])

        // No claude anywhere on the PATH and none found by Snag.
        let noClaude = try Handoff.prepare(round: round, projectFolder: project.path, in: scratch.appendingPathComponent("a"))
        var output = ""
        XCTAssertEqual(try run(noClaude, output: &output), 1)
        XCTAssertTrue(output.contains("Claude Code isn't installed, or Terminal can't find it."), output)

        // The project folder has gone.
        let gone = try Handoff.prepare(round: round, projectFolder: scratch.appendingPathComponent("moved \"away\"").path, in: scratch.appendingPathComponent("b"))
        XCTAssertEqual(try run(gone, output: &output), 1)
        XCTAssertTrue(output.contains("the project folder isn't there any more"), output)
        XCTAssertTrue(output.contains("moved \"away\""), output)

        XCTAssertTrue(Handoff.isFolder(project.path))
        XCTAssertFalse(Handoff.isFolder(try touch("a-file").path), "a file is not a project folder")
    }

    func testTheHandOverScriptIsValidZsh() throws {
        let script = Handoff.script(projectFolder: awkwardProject, sheetFile: "/tmp/it's a \"sheet\".md", claude: "/Users/x/.local/bin/claude")
        XCTAssertTrue(script.contains("path+=('/Users/x/.local/bin')"))
        let file = scratch.appendingPathComponent("check.command")
        try script.write(to: file, atomically: true, encoding: .utf8)
        let zsh = Process()
        zsh.executableURL = URL(fileURLWithPath: "/bin/zsh")
        zsh.arguments = ["-n", file.path]
        try zsh.run()
        zsh.waitUntilExit()
        XCTAssertEqual(zsh.terminationStatus, 0)
    }

    /// Runs a hand-over script the safe way: no rc files, a PATH without the real Claude Code, a made-up home.
    @discardableResult
    private func run(_ command: URL, output: inout String) throws -> Int32 {
        let zsh = Process()
        zsh.executableURL = URL(fileURLWithPath: "/bin/zsh")
        zsh.arguments = ["-f", command.path]
        zsh.environment = ["PATH": "/usr/bin:/bin", "HOME": scratch.path, "LANG": "en_GB.UTF-8"]
        let out = Pipe()
        zsh.standardOutput = out
        zsh.standardError = out
        try zsh.run()
        let data = out.fileHandleForReading.readDataToEndOfFile()
        zsh.waitUntilExit()
        output = String(decoding: data, as: UTF8.self)
        return zsh.terminationStatus
    }

    private func run(_ command: URL) throws -> Int32 {
        var ignored = ""
        return try run(command, output: &ignored)
    }

    func testTheJobSheetKeepsEachSnagOnOneLine() {
        let messy = Snag(title: "Gap\n## Not a heading", detail: "Line one.\n\n2. Not an item.", severity: .minor, box: Box(x: 0, y: 0, w: 0.1, h: 0.1))
        let sheet = JobSheet.markdown(for: WalkRound(rooms: [Room(imagePath: "/s/a.png", screen: "Home\nScreen", snags: [messy], state: .done)]))
        XCTAssertTrue(sheet.contains("## Home Screen\n"))
        XCTAssertTrue(sheet.contains("1. **Gap ## Not a heading** (minor). Line one. 2. Not an item. Region:"))
        XCTAssertFalse(sheet.hasPrefix("-"), "never read as an option by claude")
    }

    // MARK: Look again

    func testARecheckAnswerIsDroppedIfTheScreenWasInspectedAfreshMeanwhile() {
        let gap = snag("Gap")
        var room = Room(imagePath: "/a.png", snags: [gap], state: .done)
        XCTAssertTrue(room.stillMatches(asked: [gap.id]))
        room.state = .waiting
        room.snags = []
        XCTAssertFalse(room.stillMatches(asked: [gap.id]))
        room.take(ClaudeCLI.Reply(screen: "Home", snags: []))
        XCTAssertFalse(room.stillMatches(asked: [gap.id]), "new snags, not the ones asked about")
    }

    func testRecapturesDontGrowTheirNamesAndOnlySnagsOwnAreTidied() {
        let captures = URL(fileURLWithPath: "/Lib/Snag/captures", isDirectory: true)
        let first = Recheck.capturePath(replacing: "/Lib/Snag/captures/2026/Simulator – 3.png", stamp: 100)
        XCTAssertEqual(first, "/Lib/Snag/captures/2026/Simulator – 3 – recheck 100.png")
        XCTAssertEqual(Recheck.capturePath(replacing: first, stamp: 200), "/Lib/Snag/captures/2026/Simulator – 3 – recheck 200.png")

        XCTAssertTrue(Recheck.isOwnRecapture(first, capturesFolder: captures))
        XCTAssertFalse(Recheck.isOwnRecapture("/Lib/Snag/captures/2026/Simulator – 3.png", capturesFolder: captures), "the original capture is kept")
        XCTAssertFalse(Recheck.isOwnRecapture("/Users/me/Desktop/x – recheck 1.png", capturesFolder: captures), "never the owner's files")
        XCTAssertFalse(Recheck.isOwnRecapture("/Lib/Snag/captures-other/x – recheck 1.png", capturesFolder: captures))
    }

    // MARK: Failed calls

    func testAFailedCallIsDescribedPlainlyAndSaysWhetherToStop() {
        XCTAssertEqual(CallProblem(ClaudeCLI.Failure.notInstalled)?.stopsTheRest, true)
        let signedOut = CallProblem(ClaudeCLI.Failure.failed("Invalid API key · Please run /login"))
        XCTAssertEqual(signedOut?.stopsTheRest, true)
        XCTAssertTrue(signedOut?.message.hasPrefix("Claude Code isn't signed in. Run claude in Terminal and sign in, then press Try again.") ?? false)
        XCTAssertEqual(CallProblem(ClaudeCLI.Failure.failed("Claude AI usage limit reached|1700000000"))?.stopsTheRest, true)
        XCTAssertEqual(CallProblem(ClaudeCLI.Failure.failed("Claude Code stopped (exit 1)."))?.message, "Claude Code stopped (exit 1). Try again.")
        XCTAssertEqual(CallProblem(ClaudeCLI.Failure.failed("Claude Code stopped (exit 1)."))?.stopsTheRest, false)
        XCTAssertEqual(CallProblem(ClaudeCLI.Failure.unreadableReply)?.message, "Claude replied, but not with an answer he could use. Try again.")
        XCTAssertEqual(CallProblem(TimeLimit.Expired(seconds: 180))?.message, "No answer from Claude Code after 3 minutes, so he stopped waiting. Try again.")
        XCTAssertEqual(CallProblem(ImageFiles.Problem.gone("a.png"))?.stopsTheRest, false)
        XCTAssertNil(CallProblem(CancellationError()), "a cancelled call isn't reported")
        let long = String(repeating: "x", count: 500)
        XCTAssertLessThan(CallProblem(ClaudeCLI.Failure.failed(long))?.message.count ?? 999, 200)
    }

    func testATimeLimitGivesUpEvenOnWorkThatWontStop() async throws {
        let started = Date()
        do {
            _ = try await TimeLimit.run(seconds: 0.1) { () -> Int in
                // Ignores cancellation entirely, like a pipe read that never ends.
                usleep(2_000_000)
                return 1
            }
            XCTFail("should have given up")
        } catch let expired as TimeLimit.Expired {
            XCTAssertEqual(expired.seconds, 0.1)
        }
        XCTAssertLessThan(Date().timeIntervalSince(started), 1.5)
    }

    func testATimeLimitCancelsCooperativeWorkAndPassesResultsThrough() async throws {
        let cancelled = expectation(description: "work was cancelled")
        do {
            _ = try await TimeLimit.run(seconds: 0.05) { () -> Int in
                do { try await Task.sleep(nanoseconds: 5_000_000_000) } catch { cancelled.fulfill(); throw error }
                return 1
            }
            XCTFail("should have given up")
        } catch is TimeLimit.Expired {}
        await fulfillment(of: [cancelled], timeout: 2)

        let value = try await TimeLimit.run(seconds: 5) { 42 }
        XCTAssertEqual(value, 42)
        do {
            _ = try await TimeLimit.run(seconds: 5) { () -> Int in throw ClaudeCLI.Failure.unreadableReply }
            XCTFail("should have thrown")
        } catch {
            XCTAssertEqual(error as? ClaudeCLI.Failure, .unreadableReply)
        }
    }

    func testCancellingTheCallerStopsATimedCall() async {
        let task = Task { try await TimeLimit.run(seconds: 30) { () -> Int in usleep(1_000_000); return 1 } }
        try? await Task.sleep(nanoseconds: 50_000_000)
        let started = Date()
        task.cancel()
        let result = await task.result
        XCTAssertThrowsError(try result.get()) { XCTAssertTrue($0 is CancellationError) }
        XCTAssertLessThan(Date().timeIntervalSince(started), 0.8)
    }

    // MARK: Pictures Claude can read

    func testHeicAndTiffGoToClaudeAsATemporaryPng() async throws {
        let tiff = scratch.appendingPathComponent("shot.tiff")
        try writeImage(to: tiff, type: "public.tiff")
        var seen = ""
        let size = try await ImageFiles.withReadableCopy(of: tiff.path) { path -> Int in
            seen = path
            let source = try XCTUnwrap(CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, nil))
            XCTAssertEqual(CGImageSourceGetType(source) as String?, "public.png")
            return CGImageSourceCreateImageAtIndex(source, 0, nil)?.width ?? 0
        }
        XCTAssertEqual(size, 4)
        XCTAssertTrue(seen.hasSuffix("/shot.png"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: seen), "the copy is removed afterwards")

        let png = try touch("plain.png")
        let passed = try await ImageFiles.withReadableCopy(of: png.path) { $0 }
        XCTAssertEqual(passed, png.path, "a PNG goes as it is")
    }

    func testAScreenshotThatHasGoneIsNeverSentToClaude() async {
        var called = false
        do {
            _ = try await ImageFiles.withReadableCopy(of: scratch.appendingPathComponent("gone.png").path) { _ in called = true }
            XCTFail("should have thrown")
        } catch {
            XCTAssertEqual(error as? ImageFiles.Problem, .gone("gone.png"))
        }
        XCTAssertFalse(called)
    }

    private func writeImage(to url: URL, type: String) throws {
        let context = try XCTUnwrap(CGContext(data: nil, width: 4, height: 3, bitsPerComponent: 8, bytesPerRow: 0,
                                              space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 4, height: 3))
        let image = try XCTUnwrap(context.makeImage())
        let destination = try XCTUnwrap(CGImageDestinationCreateWithURL(url as CFURL, type as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, nil)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
    }

    // MARK: Settings and the not-a-snag list

    func testForgettingANotSnagKeepsOnesAddedSinceTheListWasShown() throws {
        let notSnags = NotSnagStore(file: scratch.appendingPathComponent("not-snags.json"))
        try notSnags.add(snag("Tiny logo"))
        let shownInSettings = notSnags.load()
        try notSnags.add(snag("Grey text"))   // from the main window, while Settings is open
        try notSnags.forget(shownInSettings[0])
        XCTAssertEqual(notSnags.load(), ["Grey text: d"])
    }

    func testTasteSavedEmptyOrBlankGoesBackToTheBuiltInList() throws {
        let taste = TasteStore(file: scratch.appendingPathComponent("taste.md"))
        try taste.save("- Mine.")
        XCTAssertTrue(taste.isCustom)
        try taste.save("  \n\t ")
        XCTAssertEqual(taste.load(), Rubric.defaultTaste)
        try taste.save("- Mine again.")
        try taste.save(Rubric.defaultTaste + "\n\n")
        XCTAssertFalse(taste.isCustom)
        XCTAssertFalse(FileManager.default.fileExists(atPath: taste.file.path))
        XCTAssertTrue(Rubric(taste: TasteStore(file: scratch.appendingPathComponent("none.md")).load()).prompt(imagePath: "/a.png").contains("- Alignment:"))
    }

    // MARK: Simulators

    func testSimulatorScreenshotsDontOverwriteEachOther() {
        let devices = [
            SimulatorCapture.Device(udid: "A", name: "iPhone 16"),
            SimulatorCapture.Device(udid: "B", name: "iPhone 16"),
            SimulatorCapture.Device(udid: "C", name: "iPhone 16 2"),
            SimulatorCapture.Device(udid: "D", name: "Work/Test: iPad"),
            SimulatorCapture.Device(udid: "E", name: ".hidden"),
        ]
        let names = SimulatorCapture.fileNames(for: devices)
        XCTAssertEqual(names, ["iPhone 16.png", "iPhone 16 2.png", "iPhone 16 2 2.png", "Work-Test- iPad.png", "Simulator.hidden.png"])
        XCTAssertEqual(Set(names.map { $0.lowercased() }).count, names.count)
    }

    /// A test launch keeps everything in the folder it's given, never in the owner's Application Support.
    func testSupportFolderOverride() {
        let real = AppFolders.support(environment: [:])
        XCTAssertEqual(real.lastPathComponent, "Snag")
        XCTAssertTrue(real.path.contains("Application Support"))
        XCTAssertEqual(AppFolders.support(environment: ["SNAG_SUPPORT_DIR": "/tmp/snag-walk"]).path, "/tmp/snag-walk")
        XCTAssertEqual(AppFolders.support(environment: ["SNAG_SUPPORT_DIR": "~/x"]).path, NSHomeDirectory() + "/x")
        XCTAssertEqual(AppFolders.support(environment: ["SNAG_SUPPORT_DIR": "  "]), real)
        XCTAssertEqual(AppFolders.support(environment: ["SNAG_SUPPORT_DIR": ""]), real)
    }
}
