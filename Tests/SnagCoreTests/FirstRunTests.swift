import XCTest
@testable import SnagCore

final class FirstRunTests: XCTestCase {
    func testSetupSaysWhatIsMissingFirst() {
        XCTAssertEqual(FirstRun.setup(claudeFound: false, signedOut: false), .noClaudeCode)
        XCTAssertEqual(FirstRun.setup(claudeFound: false, signedOut: true), .noClaudeCode)
        XCTAssertEqual(FirstRun.setup(claudeFound: true, signedOut: true), .signedOut)
        XCTAssertEqual(FirstRun.setup(claudeFound: true, signedOut: false), .ready)
        XCTAssertNil(FirstRun.card(for: .ready))
        XCTAssertNotNil(FirstRun.card(for: .noClaudeCode))
        XCTAssertNotNil(FirstRun.card(for: .signedOut))
    }

    func testGoAheadSaysWhatTheseScreensCost() {
        let one = FirstRun.goAhead(screens: 1, limit: 40)
        XCTAssertTrue(one.body.contains("about 6 cents for this screen"), one.body)
        XCTAssertTrue(one.body.hasPrefix("Each screen is one Claude Code request, paid from your Claude account: about 6 cents a screen on the default model"), one.body)
        XCTAssertTrue(one.body.contains("Nothing has been sent yet"))
        let many = FirstRun.goAhead(screens: 30, limit: 40)
        XCTAssertTrue(many.body.contains("about $1.80 for these 30 screens"), many.body)
        XCTAssertTrue(many.body.contains("He takes on at most 40 new screens at a time. Change that, or the model, in Settings."), many.body)
        XCTAssertFalse(many.body.contains("—"))
        XCTAssertEqual(FirstRun.goAheadButton(screens: 1), "Inspect this screen")
        XCTAssertEqual(FirstRun.goAheadButton(screens: 3), "Inspect 3 screens")
    }

    func testAnAgentCantSpendBeforeTheOwnerHasAgreed() {
        XCTAssertNil(FirstRun.agentRefusal(setup: .ready, costAgreed: true))
        XCTAssertNotNil(FirstRun.agentRefusal(setup: .ready, costAgreed: false))
        XCTAssertNotNil(FirstRun.agentRefusal(setup: .noClaudeCode, costAgreed: true))
        XCTAssertNotNil(FirstRun.agentRefusal(setup: .signedOut, costAgreed: true))
        XCTAssertTrue(FirstRun.agentRefusal(setup: .ready, costAgreed: false)!.contains("paid call"))
    }

    func testSignInScriptQuotesThePath() {
        let script = FirstRun.signInScript(claude: "/Users/o'neil/.local/bin/claude")
        XCTAssertTrue(script.hasPrefix("#!/bin/zsh\n"))
        XCTAssertTrue(script.contains(#"'/Users/o'\''neil/.local/bin/claude' auth login"#), script)
    }

    func testClaudeIsPickedOutOfWhatAShellPrints() {
        let noisy = "Restored session\nclaude: aliased to npx claude\n/Users/x/.nvm/versions/node/v22.1.0/bin/claude\n"
        XCTAssertEqual(FirstRun.claudePath(inShellOutput: noisy) { _ in true }, "/Users/x/.nvm/versions/node/v22.1.0/bin/claude")
        XCTAssertNil(FirstRun.claudePath(inShellOutput: noisy) { _ in false }, "a path with nothing at it isn't one")
        XCTAssertNil(FirstRun.claudePath(inShellOutput: "claude not found\n") { _ in true })
        XCTAssertNil(FirstRun.claudePath(inShellOutput: "/usr/bin/somethingelse\n") { _ in true })
    }

    func testATestLaunchNamesItsOwnClaude() {
        let named = [ClaudeCLI.overrideVariable: "/tmp/fake/claude"]
        XCTAssertEqual(ClaudeCLI.locate(home: "/Users/x", environment: named) { $0 == "/tmp/fake/claude" }, "/tmp/fake/claude")
        // Named but not there: "not installed", even with a real one in a usual place.
        XCTAssertNil(ClaudeCLI.locate(home: "/Users/x", environment: named) { $0 == "/opt/homebrew/bin/claude" })
        XCTAssertEqual(ClaudeCLI.locate(home: "/Users/x", environment: [:]) { $0 == "/opt/homebrew/bin/claude" }, "/opt/homebrew/bin/claude")
    }
}
