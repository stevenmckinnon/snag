import XCTest
@testable import SnagCore

/// Which line of the owner's list a snag comes under, so the kinds he dismisses most can be seen.
final class SnagKindTests: XCTestCase {
    func testKindsAreTheNamesOfTheLinesInTheList() {
        XCTAssertEqual(Rubric.kinds(in: Rubric.defaultTaste),
                       ["Alignment", "Spacing", "Balance", "Full width", "Rows", "Overlap and clipping", "Artwork",
                        "Consistency", "Colour meaning", "Out of place", "Materials"])
        // The owner's own words: a line needs a short name before a colon to be a kind.
        let own = """
        - Spacing: gaps are even.
        Buttons line up.
        - Leave alone: what is drawn inside a mockup.
        - Nothing is cut off mid-word, and note this: a sentence with a colon is not a name.
        - spacing: said twice.
        """
        XCTAssertEqual(Rubric.kinds(in: own), ["Spacing", "Leave alone"])
        XCTAssertEqual(Rubric.kinds(in: "Things should look right."), [])
    }

    func testHeIsAskedForAKindOnlyWhenTheListHasNames() throws {
        let named = Rubric()
        let schema = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(named.schema.utf8)) as? [String: Any])
        let item = (((schema["properties"] as! [String: Any])["snags"] as! [String: Any])["items"] as! [String: Any])
        let kind = try XCTUnwrap((item["properties"] as! [String: Any])["kind"] as? [String: Any])
        XCTAssertEqual(kind["enum"] as? [String], Rubric.kinds(in: Rubric.defaultTaste) + [Rubric.otherKind])
        XCTAssertTrue((item["required"] as! [String]).contains("kind"))
        XCTAssertTrue(named.prompt(imagePath: "/x.png").contains("- `kind`: the line of the owner's list above that it comes under"))

        let plain = Rubric(taste: "Things should look right.")
        XCTAssertEqual(plain.schema, Rubric.schema)
        XCTAssertFalse(plain.schema.contains("\"kind\""))
        XCTAssertFalse(plain.prompt(imagePath: "/x.png").contains("`kind`"))
    }

    func testAReplysKindIsKeptOnTheSnagAndSaved() throws {
        let reply = """
        {"screen":"iPhone, home","snags":[
          {"title":"Two left margins","detail":"d","severity":"minor","box":{"x":0,"y":0,"w":0.5,"h":0.5},"kind":" Alignment "},
          {"title":"Odd shadow","detail":"d","severity":"minor","box":{"x":0,"y":0,"w":0.5,"h":0.5},"kind":""},
          {"title":"No kind given","detail":"d","severity":"major","box":{"x":0,"y":0,"w":0.5,"h":0.5}}]}
        """
        var room = Room(imagePath: "/x.png")
        room.take(try JSONDecoder().decode(ClaudeCLI.Reply.self, from: Data(reply.utf8)))
        XCTAssertEqual(room.snags.map(\.kind), ["Alignment", nil, nil])

        let saved = try JSONEncoder().encode(room.snags)
        XCTAssertEqual(try JSONDecoder().decode([Snag].self, from: saved).map(\.kind), ["Alignment", nil, nil])
        // A snag without one is saved as it always was.
        let text = String(decoding: try JSONEncoder().encode(room.snags[2]), as: UTF8.self)
        XCTAssertFalse(text.contains("\"kind\""))
    }

    func testRulingsKeepTheKindAndCountByIt() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("snag-kind-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("a.png")
        try Data([1]).write(to: file)
        let room = Room(imagePath: file.path, screen: "home", state: .done)
        let store = RulingStore(folder: folder.appendingPathComponent("rulings"))
        func snag(_ title: String, _ kind: String?) -> Snag {
            Snag(title: title, detail: "d", severity: .minor, box: Box(x: 0, y: 0, w: 1, h: 1), kind: kind)
        }
        try store.record(snag("a", "Spacing"), on: room, job: "j", verdict: .notASnag, by: .owner)
        try store.record(snag("b", "Spacing"), on: room, job: "j", verdict: .notASnag, by: .owner)
        try store.record(snag("c", "Spacing"), on: room, job: "j", verdict: .real, by: .owner)
        try store.record(snag("d", "Alignment"), on: room, job: "j", verdict: .real, by: .owner)
        try store.record([.init(snag("e", nil), on: room, job: "j", verdict: .notASnag, by: .owner)])
        try store.recordMissed("He missed this", on: room, job: "j")

        let kept = store.load()
        XCTAssertEqual(kept.map(\.kind), ["Spacing", "Spacing", "Spacing", "Alignment", nil, nil])
        // Most dismissed first. Ones with no kind (kept before this, or written in) aren't counted.
        XCTAssertEqual(RulingStore.byKind(kept).map { "\($0.kind) \($0.real) \($0.notASnag)" }, ["Spacing 1 2", "Alignment 1 0"])
        XCTAssertEqual(RulingStore.kindLines(kept), ["By kind (4 of 6 rulings have one):", "- Spacing: 1 real, 2 not a snag", "- Alignment: 1 real, 0 not a snag"])
        XCTAssertEqual(RulingStore.kindLines([]), [])
    }
}
