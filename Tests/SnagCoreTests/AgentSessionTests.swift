import XCTest
@testable import SnagCore

final class AgentSessionTests: XCTestCase {
    private let clean = ["HOME": "/Users/x", "PATH": "/usr/bin", "TMPDIR": "/tmp"]
    private let app = "/Applications/Snag.app"

    func testAnAppOpenedInsideAnAgentsSessionStartsACleanCopy() {
        var marked = clean
        marked["T3CODE_THREAD_ID"] = "abc"
        XCTAssertTrue(AgentSession.shouldRelaunch(environment: marked, arguments: ["Snag"], bundlePath: app))
        XCTAssertTrue(AgentSession.shouldRelaunch(environment: ["CLAUDE_CODE_SESSION_ID": "1"], arguments: ["Snag"], bundlePath: app))
        XCTAssertTrue(AgentSession.shouldRelaunch(environment: ["CLAUDECODE": "1"], arguments: ["Snag"], bundlePath: app))
        XCTAssertFalse(AgentSession.shouldRelaunch(environment: clean, arguments: ["Snag"], bundlePath: app))
    }

    func testTheServerCommandLineRunsTestLaunchesAndTheCleanCopyAreLeftAlone() {
        let marked = ["T3CODE_THREAD_ID": "abc"]
        XCTAssertFalse(AgentSession.shouldRelaunch(environment: marked, arguments: ["Snag", "--mcp"], bundlePath: app))
        XCTAssertFalse(AgentSession.shouldRelaunch(environment: marked, arguments: ["Snag", AgentSession.relaunchedFlag, "YES"], bundlePath: app))
        XCTAssertFalse(AgentSession.shouldRelaunch(environment: marked, arguments: ["Snag"], bundlePath: "/code/snag/.build/debug"))
        var test = marked
        test[AppFolders.overrideVariable] = "/tmp/snag-test"
        XCTAssertFalse(AgentSession.shouldRelaunch(environment: test, arguments: ["Snag"], bundlePath: app))
    }

    func testTheAppIsOpenedWithNothingOfTheCallersEnvironment() {
        let wake = AgentSession.opening(app)
        XCTAssertEqual(wake.environment, [:])
        XCTAssertEqual(wake.arguments, ["-g", app])
        let again = AgentSession.opening(app, relaunch: true)
        XCTAssertEqual(again.environment, [:])
        XCTAssertEqual(again.arguments, ["-n", app, "--args", AgentSession.relaunchedFlag, "YES"])
    }
}
