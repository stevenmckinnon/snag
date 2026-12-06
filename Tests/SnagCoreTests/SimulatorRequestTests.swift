import XCTest
@testable import SnagCore

final class SimulatorRequestTests: XCTestCase {
    private typealias Device = SimulatorCapture.Device
    private let phone = SimulatorCapture.Device(udid: "AAAA-1111", name: "iPhone 16 Pro")
    private let pad = SimulatorCapture.Device(udid: "BBBB-2222", name: "iPad Pro 13-inch (M4)")
    private let tv = SimulatorCapture.Device(udid: "CCCC-3333", name: "Apple TV 4K")

    private func snag(_ title: String, claim: String? = nil, status: SnagStatus = .open) -> Snag {
        var snag = Snag(title: title, detail: "d", severity: .minor, box: Box(x: 0, y: 0, w: 0.1, h: 0.1), status: status)
        snag.claim = claim
        return snag
    }

    private func refusal<T>(_ result: Result<T, AgentWork.Refusal>) -> String? {
        if case .failure(let refusal) = result { return refusal.message }
        return nil
    }

    // MARK: Which job

    func testASimulatorsScreensNeedAJobNamed() {
        var book = JobBook()
        book.open(source: JobSource.app("Bin Man"), name: "Bin Man")
        let said = refusal(AgentWork.simulatorTarget(named: nil, in: book))
        XCTAssertTrue(said?.contains("say which job") ?? false)
        XCTAssertTrue(said?.contains("Bin Man") ?? false)
        XCTAssertEqual(try AgentWork.simulatorTarget(named: "bin man", in: book).get(), .job(book.openID))
        XCTAssertEqual(try AgentWork.simulatorTarget(named: " Marquee ", in: book).get(), .new(name: "Marquee", source: nil))
    }

    // MARK: Which simulator

    func testTheOnlyRunningSimulatorIsTheOne() throws {
        XCTAssertEqual(try AgentWork.devices(nil, from: [phone]).get(), [phone])
        XCTAssertTrue(refusal(AgentWork.devices(nil, from: []))?.contains("No simulators are running") ?? false)
    }

    func testWithSeveralRunningTheAgentHasToSayWhich() throws {
        let said = refusal(AgentWork.devices(nil, from: [phone, pad]))
        XCTAssertTrue(said?.contains("iPhone 16 Pro, iPad Pro 13-inch (M4)") ?? false)
        XCTAssertEqual(try AgentWork.devices("ipad", from: [phone, pad, tv]).get(), [pad])
        XCTAssertEqual(try AgentWork.devices("iPhone 16 Pro", from: [phone, pad]).get(), [phone])
        XCTAssertEqual(try AgentWork.devices("cccc-3333", from: [phone, pad, tv]).get(), [tv])
        XCTAssertTrue(refusal(AgentWork.devices("Vision", from: [phone, pad]))?.contains("No running simulator matches") ?? false)
    }

    func testANameTwoSimulatorsShareIsNotGuessedAt() throws {
        let other = Device(udid: "DDDD-4444", name: "iPhone 16 Pro")
        XCTAssertTrue(refusal(AgentWork.devices("iPhone 16 Pro", from: [phone, other]))?.contains("UDID") ?? false)
        // An exact name wins over a longer one that contains it.
        let max = Device(udid: "EEEE-5555", name: "iPhone 16 Pro Max")
        XCTAssertEqual(try AgentWork.devices("iphone 16 pro", from: [phone, max]).get(), [phone])
    }

    // MARK: The same screen twice

    private func print(_ value: UInt8, corner: UInt8? = nil) -> Fingerprint {
        var cells = [UInt8](repeating: value, count: Fingerprint.defaultSide * Fingerprint.defaultSide)
        if let corner { cells[0] = corner }
        return Fingerprint(cells: cells)
    }

    func testAScreenAlreadyOnTheJobIsNotInspectedTwice() {
        let home = Room(imagePath: "/tmp/a.png", snags: [snag("Clipped")], state: .done, simulator: "iPhone 16 Pro")
        let settings = Room(imagePath: "/tmp/b.png", state: .done, simulator: "iPhone 16 Pro")
        let known: [(room: Room, print: Fingerprint?)] = [(home, print(40)), (settings, print(200)), (settings, nil)]
        // A clock ticking in one corner is still the same screen.
        XCTAssertEqual(AgentWork.repeated(print(40, corner: 255), among: known)?.id, home.id)
        XCTAssertNil(AgentWork.repeated(print(120), among: known))
        XCTAssertNil(AgentWork.repeated(nil, among: known))
        let said = AgentWork.alreadyInspected(home)
        XCTAssertTrue(said.contains(AgentServer.short(home.id)))
        XCTAssertTrue(said.contains("1 open snag"))
    }

    // MARK: Looking again at one screen

    func testOnlyASimulatorScreenWithSomethingOpenCanBeLookedAgainAt() throws {
        let sim = Room(imagePath: "/tmp/iPhone 16 Pro.png", snags: [snag("Clipped", claim: "Fixed")], state: .done, simulator: "iPhone 16 Pro")
        let clean = Room(imagePath: "/tmp/iPhone 16 Pro 2.png", snags: [snag("Old", status: .fixed)], state: .done, simulator: "iPhone 16 Pro")
        let given = Room(imagePath: "/tmp/shot.png", snags: [snag("Wraps")], state: .done)
        let page = Room(imagePath: "/tmp/p.png", snags: [snag("Wide")], state: .done,
                        web: WebOrigin(url: "https://usedashbar.com/", size: .phone, look: .dark, slice: 1))
        let book = JobBook(jobs: [Job(name: "Marquee", round: WalkRound(rooms: [sim, clean, given, page]))])

        let found = try AgentWork.screenToLookAgain("[\(AgentServer.short(sim.id))]", in: book).get()
        XCTAssertEqual(found.room.id, sim.id)
        XCTAssertEqual(found.job.name, "Marquee")
        XCTAssertTrue(refusal(AgentWork.screenToLookAgain(AgentServer.short(clean.id), in: book))?.contains("Nothing is open") ?? false)
        XCTAssertTrue(refusal(AgentWork.screenToLookAgain(AgentServer.short(given.id), in: book))?.contains("the owner gave") ?? false)
        XCTAssertTrue(refusal(AgentWork.screenToLookAgain(AgentServer.short(page.id), in: book))?.contains("without screen") ?? false)
        XCTAssertTrue(refusal(AgentWork.screenToLookAgain("zzzz", in: book))?.contains("No screen with the id") ?? false)
        XCTAssertTrue(refusal(AgentWork.screenToLookAgain(" ", in: book))?.contains("Give the screen's id") ?? false)
    }

    func testASimulatorScreenIsKeptAsOneAndIsNotMistakenForAWebPage() throws {
        // A device name that happens to read like a web capture's label must not be loaded as a page.
        let room = Room(imagePath: "/tmp/usedashbar.com – home – phone.png", state: .done, simulator: "iPhone 16 Pro")
        XCTAssertNil(room.webOrigin)
        let back = try JSONDecoder().decode(Room.self, from: JSONEncoder().encode(room))
        XCTAssertEqual(back.simulator, "iPhone 16 Pro")
        // A screen saved before simulators were kept has none.
        let old = #"{"imagePath":"/tmp/a.png","snags":[]}"#
        XCTAssertNil(try JSONDecoder().decode(Room.self, from: Data(old.utf8)).simulator)
    }

    // MARK: What the agent is told

    func testAfterInspectingASimulatorTheAgentIsToldToPutTheScreenBackUp() {
        let room = Room(imagePath: "/tmp/iPhone 16 Pro.png", screen: "iPhone, guide", snags: [snag("Clipped")], state: .done, simulator: "iPhone 16 Pro")
        let said = AgentWork.inspected([room], job: "Marquee", notes: [], simulator: true)
        XCTAssertTrue(said.contains("put this screen back up on the simulator and call look_again with its screen id"))
        XCTAssertTrue(said.contains("Screen id: \(AgentServer.short(room.id))"))
        XCTAssertFalse(AgentWork.inspected([room], job: "Marquee", notes: []).contains("simulator"))
        XCTAssertTrue(AgentWork.differentScreen(room).contains("iPhone, guide"))
        XCTAssertTrue(AgentWork.simulatorScreens([room]).contains("\(AgentServer.short(room.id)) (iPhone, guide)"))
    }

    func testTheHandOverPromptCoversSimulatorScreensOnlyWhenThereAreSome() {
        XCTAssertFalse(AgentServer.prompt(job: "Marquee").contains("simulator"))
        XCTAssertTrue(AgentServer.prompt(job: "Marquee", simulator: true).contains("call look_again with its screen id"))
    }
}
