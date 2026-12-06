import XCTest
@testable import SnagCore

final class UpdatePolicyTests: XCTestCase {
    private let released: [String: Any] = ["SUFeedURL": "https://example.com/appcast.xml", "SUPublicEDKey": "key"]

    func testOnlyAReleasedInstalledCopyChecks() {
        XCTAssertEqual(UpdatePolicy.decide(bundlePath: "/Applications/Snag.app", info: released, arguments: ["Snag"], isolated: false), .active)
        // The clean relaunch out of an agent's session passes a setting, not a command.
        XCTAssertEqual(UpdatePolicy.decide(bundlePath: "/Applications/Snag.app", info: released,
                                           arguments: ["Snag", AgentSession.relaunchedFlag, "YES"], isolated: false), .active)
    }

    func testEverythingElseStaysOff() {
        func off(_ path: String = "/Applications/Snag.app", _ info: [String: Any]? = nil, _ arguments: [String] = ["Snag"], isolated: Bool = false) -> Bool {
            !UpdatePolicy.decide(bundlePath: path, info: info ?? released, arguments: arguments, isolated: isolated).isActive
        }
        XCTAssertTrue(off("/Users/me/snag/.build/release"))
        XCTAssertTrue(off("/Applications/Snag.app", [:]))
        XCTAssertTrue(off("/Applications/Snag.app", ["SUFeedURL": "https://example.com/appcast.xml"]))
        XCTAssertTrue(off(isolated: true))
        XCTAssertTrue(off("/Applications/Snag.app", nil, ["Snag", "--mcp"]))
        XCTAssertTrue(off("/Applications/Snag.app", nil, ["Snag", "--house", "x.md", "--inspect", "a.png"]))
    }

    func testOldSettingsAreCarriedOnceAndNeverOverwrite() {
        let old: [String: Any] = ["model": "sonnet", "screenLimit": 20, "NSWindow Frame main": "0 0 1 1", "AppleLanguages": ["en"]]
        let copied = SettingsCarryOver.toCopy(old: old, new: ["screenLimit": 60])
        XCTAssertEqual(copied["model"] as? String, "sonnet")
        XCTAssertNil(copied["screenLimit"])
        XCTAssertNil(copied["NSWindow Frame main"])
        XCTAssertNil(copied["AppleLanguages"])
        XCTAssertTrue(SettingsCarryOver.toCopy(old: old, new: [SettingsCarryOver.doneKey: true]).isEmpty)
        XCTAssertTrue(SettingsCarryOver.toCopy(old: nil, new: [:]).isEmpty)
    }
}
