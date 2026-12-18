import XCTest
@testable import SnagCore

final class AgentServerTests: XCTestCase {
    private var folder: URL!

    override func setUp() {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("snag-agent-\(UUID().uuidString)")
    }

    override func tearDown() { try? FileManager.default.removeItem(at: folder) }

    private func book() -> (JobBook, Room, Room) {
        let first = Snag(title: "Button off centre", detail: "Sits 4pt left.", severity: .major, box: Box(x: 0.1, y: 0.2, w: 0.3, h: 0.1))
        let second = Snag(title: "Clipped\ntitle", detail: "Cut at the right edge.", severity: .minor, box: Box(x: 0, y: 0, w: 1, h: 0.1))
        let done = Snag(title: "Old", detail: "", severity: .minor, box: Box(x: 0, y: 0, w: 0.1, h: 0.1), status: .fixed)
        let home = Room(imagePath: "/tmp/Bin Man – 1.png", screen: "macOS, home", snags: [first, second, done], state: .done)
        let other = Room(imagePath: "/tmp/usedashbar.com – home – phone.png", snags: [Snag(title: "Wraps", detail: "", severity: .minor, box: Box(x: 0, y: 0, w: 1, h: 1))], state: .done)
        var book = JobBook()
        book.open(source: JobSource.app("Bin Man"), name: "Bin Man")
        book.open.round.rooms = [home]
        book.setProjectFolder("/code/bin-man", for: book.openID)
        book.open(source: JobSource.site("usedashbar.com"), name: "usedashbar.com")
        book.open.round.rooms = [other]
        return (book, home, other)
    }

    private func server(_ book: JobBook, image: Data? = Data([1, 2, 3])) -> AgentServer {
        AgentServer(version: "1.0", inbox: ClaimInbox(folder: folder), book: { book }, screenshot: { _ in image })
    }

    private func ask(_ server: AgentServer, _ method: String, _ params: [String: Any] = [:], id: Any = 1) -> [String: Any] {
        let line = AgentServer.encode(["jsonrpc": "2.0", "id": id, "method": method, "params": params])
        let reply = server.handle(line: line)!
        XCTAssertFalse(reply.contains("\n"), "one message per line")
        return try! JSONSerialization.jsonObject(with: Data(reply.utf8)) as! [String: Any]
    }

    private func text(_ reply: [String: Any]) -> String {
        let content = (reply["result"] as! [String: Any])["content"] as! [[String: Any]]
        return content[0]["text"] as! String
    }

    private func call(_ server: AgentServer, _ tool: String, _ arguments: [String: Any] = [:]) -> [String: Any] {
        ask(server, "tools/call", ["name": tool, "arguments": arguments])
    }

    func testAnAgentIsToldTheJobsHouseRulesWithItsSnags() {
        var (book, _, _) = book()
        XCTAssertFalse(text(call(server(book), "get_snags", ["job": "Bin Man"])).contains("house rules"))
        book.setHouseRules("- The lid is drawn off centre on purpose.", for: book.jobs.first { $0.name == "Bin Man" }!.id)
        let told = text(call(server(book), "get_snags", ["job": "Bin Man"]))
        XCTAssertTrue(told.contains("house rules for this job"))
        XCTAssertTrue(told.contains("- The lid is drawn off centre on purpose."))
        // Another job's rules are not this one's.
        XCTAssertFalse(text(call(server(book), "get_snags", ["job": "usedashbar.com"])).contains("lid"))
    }

    func testHandshakeAndToolList() {
        let server = server(book().0)
        let hello = ask(server, "initialize", ["protocolVersion": "2024-11-05", "capabilities": [:], "clientInfo": ["name": "t", "version": "1"]])
        let result = hello["result"] as! [String: Any]
        XCTAssertEqual(result["protocolVersion"] as? String, "2024-11-05")
        XCTAssertEqual((result["serverInfo"] as! [String: Any])["name"] as? String, "snag")
        // A version this server doesn't know: it answers with its own newest.
        let newer = ask(server, "initialize", ["protocolVersion": "2099-01-01"])["result"] as! [String: Any]
        XCTAssertEqual(newer["protocolVersion"] as? String, AgentServer.protocolVersions[0])

        XCTAssertNil(server.handle(line: #"{"jsonrpc":"2.0","method":"notifications/initialized"}"#))
        let tools = (ask(server, "tools/list")["result"] as! [String: Any])["tools"] as! [[String: Any]]
        XCTAssertEqual(tools.map { $0["name"] as! String }, ["list_jobs", "get_snags", "get_screenshot", "mark_fixed", "query_snag", "inspect_page", "inspect_simulator", "look_again", "wait_for_snag"])
        XCTAssertNotNil(ask(server, "nope")["error"])
        XCTAssertNotNil(ask(server, "tools/call", ["name": "nope"])["error"])
        XCTAssertTrue(server.handle(line: "not json")!.contains("-32700"))
    }

    func testListsJobsAndSnags() {
        let (book, home, _) = book()
        let server = server(book)
        let jobs = text(call(server, "list_jobs"))
        XCTAssertTrue(jobs.contains("- Bin Man: 2 open snags on 1 screen. Project folder: /code/bin-man."))
        XCTAssertTrue(jobs.contains("- usedashbar.com: 1 open snag on 1 screen. Project folder: not chosen."))

        let snags = text(call(server, "get_snags", ["job": "bin man"]))
        XCTAssertTrue(snags.hasPrefix("# Snag list: Bin Man"))
        XCTAssertTrue(snags.contains("Screen id: \(AgentServer.short(home.id)). Screenshot file: /tmp/Bin Man – 1.png"))
        XCTAssertTrue(snags.contains("- [\(AgentServer.short(home.snags[0].id))] **Button off centre** (major). Sits 4pt left. Region: x 10%, y 20%, 30% wide, 10% tall."))
        XCTAssertTrue(snags.contains("**Clipped title**"), "the model's line breaks can't split an item")
        XCTAssertFalse(snags.contains("Old"), "fixed snags are left out")
        XCTAssertFalse(snags.contains("Wraps"), "another job's snags are left out")

        // Two jobs have open snags, so one has to be named.
        let vague = call(server, "get_snags")
        XCTAssertEqual((vague["result"] as! [String: Any])["isError"] as? Bool, true)
        XCTAssertTrue(text(vague).contains("Bin Man, usedashbar.com"))
        XCTAssertTrue(text(call(server, "get_snags", ["job": "Marquee"])).contains("No job called"))
    }

    func testScreenshotComesBackAsAnImage() {
        let (book, home, _) = book()
        let reply = call(server(book), "get_screenshot", ["screen": AgentServer.short(home.id)])
        let content = (reply["result"] as! [String: Any])["content"] as! [[String: Any]]
        XCTAssertEqual(content[1]["type"] as? String, "image")
        XCTAssertEqual(content[1]["mimeType"] as? String, "image/jpeg")
        XCTAssertEqual(content[1]["data"] as? String, Data([1, 2, 3]).base64EncodedString())

        let gone = call(server(book, image: nil), "get_screenshot", ["screen": AgentServer.short(home.id)])
        XCTAssertEqual((gone["result"] as! [String: Any])["isError"] as? Bool, true)
        XCTAssertTrue(text(call(server(book), "get_screenshot", ["screen": "zzzz"])).contains("No screen"))
    }

    func testReportingFixedGoesThroughTheInbox() {
        var (book, home, _) = book()
        let server = server(book)
        let id = AgentServer.short(home.snags[0].id)
        let said = text(call(server, "mark_fixed", ["snags": [id, "ffffffff"], "note": "Centred it in\nHeader.swift"]))
        XCTAssertTrue(said.contains("Reported 1 fixed: Button off centre"))
        XCTAssertTrue(said.contains("Not found, so not reported: ffffffff"))

        // The saved jobs are untouched, but the agent already sees its report.
        XCTAssertEqual(book.room(home.id)?.snags[0].claim, nil)
        let after = text(call(server, "get_snags", ["job": "Bin Man"]))
        XCTAssertTrue(after.contains("## Already reported fixed"))
        XCTAssertTrue(after.contains("- [\(id)] Button off centre"))
        XCTAssertTrue(text(call(server, "list_jobs")).contains("1 open snag on 1 screen, 1 reported fixed"))

        // The app takes it in: the snag is still open, with the agent's words on it.
        let inbox = ClaimInbox(folder: folder)
        let claims = inbox.drain()
        XCTAssertEqual(claims.map(\.note), ["Centred it in Header.swift"])
        XCTAssertEqual(book.take(claims[0]), 1)
        let snag = book.room(home.id)!.snags[0]
        XCTAssertEqual(snag.status, .open)
        XCTAssertTrue(snag.isClaimed)
        XCTAssertTrue(inbox.pending().isEmpty)

        // Nothing real named: an error, and nothing in the inbox.
        let none = call(server, "mark_fixed", ["snags": ["ffffffff"]])
        XCTAssertEqual((none["result"] as! [String: Any])["isError"] as? Bool, true)
        XCTAssertTrue(inbox.pending().isEmpty)
    }

    func testAClaimSurvivesSavingAndAFixedSnagIsNotClaimed() throws {
        var snag = Snag(title: "t", detail: "", severity: .minor, box: Box(x: 0, y: 0, w: 1, h: 1), claim: "did it")
        let back = try JSONDecoder().decode(Snag.self, from: JSONEncoder().encode(snag))
        XCTAssertEqual(back.claim, "did it")
        snag.status = .fixed
        XCTAssertFalse(snag.isClaimed)
        // A snag saved before claims existed still opens.
        let old = #"{"title":"t","box":{"x":0,"y":0,"w":1,"h":1}}"#
        XCTAssertNil(try JSONDecoder().decode(Snag.self, from: Data(old.utf8)).claim)
    }

    func testAnAgentCanQueryButNotDismiss() {
        var (book, home, _) = book()
        let server = server(book)
        let id = AgentServer.short(home.snags[0].id)
        let said = text(call(server, "query_snag", ["snag": id, "reason": "Offset matches the icon grid in tokens.ts"]))
        XCTAssertTrue(said.hasPrefix("Queried: Button off centre."))

        // It is off the to-do list and listed with its reason, so the next session doesn't argue it again.
        let after = text(call(server, "get_snags", ["job": "Bin Man"]))
        XCTAssertTrue(after.contains("## Already queried"))
        XCTAssertTrue(after.contains("- [\(id)] Button off centre. Queried because: Offset matches the icon grid in tokens.ts"))
        XCTAssertTrue(text(call(server, "list_jobs")).contains("1 open snag on 1 screen, 1 queried"))

        // Taken in by the app, the snag is still open: only the owner can dismiss it.
        let claim = ClaimInbox(folder: folder).drain()[0]
        XCTAssertEqual(claim.kind, .query)
        XCTAssertEqual(book.take(claim), 1)
        var snag = book.room(home.id)!.snags[0]
        XCTAssertEqual(snag.status, .open)
        XCTAssertTrue(snag.isQueried)
        XCTAssertFalse(snag.isUntouched)

        // A later report that it was fixed after all replaces the query.
        book.take(Claim(snags: [snag.id], note: "Moved it", kind: .fixed))
        snag = book.room(home.id)!.snags[0]
        XCTAssertTrue(snag.isClaimed)
        XCTAssertFalse(snag.isQueried)

        // No reason, or no such snag: refused.
        for arguments in [["snag": id], ["snag": "ffffffff", "reason": "x"]] {
            let reply = call(server, "query_snag", arguments)
            XCTAssertEqual((reply["result"] as! [String: Any])["isError"] as? Bool, true)
        }
        // A claim written before queries existed reads as a fix.
        let old = #"{"snags":[],"note":"n","at":0}"#
        XCTAssertEqual(try? JSONDecoder().decode(Claim.self, from: Data(old.utf8)).kind, .fixed)
    }

    func testSetupLines() {
        XCTAssertEqual(AgentServer.claudeCodeCommand(executable: "/Applications/Snag.app/Contents/MacOS/Snag"),
                       "claude mcp add --scope user snag -- \"/Applications/Snag.app/Contents/MacOS/Snag\" --mcp")
        let config = try! JSONSerialization.jsonObject(with: Data(AgentServer.config(executable: "/a b/Snag").utf8)) as! [String: Any]
        let snag = (config["mcpServers"] as! [String: Any])["snag"] as! [String: Any]
        XCTAssertEqual(snag["command"] as? String, "/a b/Snag")
        XCTAssertEqual(snag["args"] as? [String], ["--mcp"])
        XCTAssertTrue(AgentServer.prompt(job: "Bin Man").hasPrefix("Fix the open snags on the \"Bin Man\" job in Snag."))
    }

    /// Each client's own way in. The shapes are the clients', so a change here should come from their docs.
    func testConnectRecipes() {
        let snag = "/Applications/Snag.app/Contents/MacOS/Snag"
        XCTAssertEqual(AgentClient.codex.snippet(executable: snag), "codex mcp add snag -- \"\(snag)\" --mcp")
        XCTAssertEqual(AgentClient.gemini.snippet(executable: snag), "gemini mcp add --scope user snag \"\(snag)\" --mcp")
        XCTAssertEqual(AgentClient.opencode.snippet(executable: snag), "opencode mcp add snag --global -- \"\(snag)\" --mcp")
        XCTAssertEqual(AgentClient.vsCode.snippet(executable: snag),
                       #"code --add-mcp '{"args":["--mcp"],"command":"/Applications/Snag.app/Contents/MacOS/Snag","name":"snag","type":"stdio"}'"#)

        func servers(_ client: AgentClient, under key: String, executable: String = "/a b/Snag") -> [String: Any] {
            let object = try! JSONSerialization.jsonObject(with: Data(client.snippet(executable: executable).utf8)) as! [String: Any]
            return (object[key] as! [String: Any])["snag"] as! [String: Any]
        }
        for client in [AgentClient.claudeDesktop, .other] {
            let entry = servers(client, under: "mcpServers")
            XCTAssertEqual(entry["command"] as? String, "/a b/Snag")
            XCTAssertEqual(entry["args"] as? [String], ["--mcp"])
            XCTAssertNil(entry["type"])
        }
        XCTAssertEqual(servers(.cursor, under: "mcpServers")["type"] as? String, "stdio")
        let zed = servers(.zed, under: "context_servers")
        XCTAssertEqual(zed["command"] as? String, "/a b/Snag")
        XCTAssertNotNil(zed["env"] as? [String: Any])

        // A path a shell would otherwise take apart stays one argument.
        XCTAssertEqual(AgentClient.claudeCode.snippet(executable: "/My $Apps/Sn\"ag"),
                       #"claude mcp add --scope user snag -- "/My \$Apps/Sn\"ag" --mcp"#)
        XCTAssertTrue(AgentClient.vsCode.snippet(executable: "/it's/Snag").contains(#"/it'\''s/Snag"#))

        // Every client has a name, somewhere to put the snippet, and a snippet that starts Snag as a server.
        for client in AgentClient.allCases {
            XCTAssertFalse(client.name.isEmpty)
            XCTAssertFalse(client.steps.isEmpty)
            let snippet = client.snippet(executable: snag)
            XCTAssertTrue(snippet.contains(snag) && snippet.contains("--mcp"), client.name)
            XCTAssertEqual(client.copyLabel, client.kind == .command ? "Copy command" : "Copy config")
        }
        XCTAssertEqual(AgentClient.allCases.first, .claudeCode)
        XCTAssertEqual(AgentClient.allCases.last, .other)
    }
}
