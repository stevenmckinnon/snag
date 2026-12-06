import XCTest
@testable import SnagCore

final class SitemapTests: XCTestCase {
    private let site = URL(string: "https://example.com")!

    private func urlset(_ locations: [String]) -> Data {
        let entries = locations.map { "<url><loc>\($0)</loc><lastmod>2026-01-01</lastmod></url>" }.joined(separator: "\n")
        return Data("""
        <?xml version="1.0" encoding="UTF-8"?>
        <urlset xmlns="http://www.sitemaps.org/schemas/sitemap/0.9">
        \(entries)
        </urlset>
        """.utf8)
    }

    private func index(_ locations: [String]) -> Data {
        let entries = locations.map { "<sitemap><loc>\($0)</loc></sitemap>" }.joined(separator: "\n")
        return Data("""
        <?xml version="1.0" encoding="UTF-8"?>
        <sitemapindex xmlns="http://www.sitemaps.org/schemas/sitemap/0.9">
        \(entries)
        </sitemapindex>
        """.utf8)
    }

    // MARK: Reading

    func testReadsThePagesOutOfAUrlset() {
        let document = Sitemap.parse(urlset(["https://example.com/", " https://example.com/pricing\n"]))
        XCTAssertEqual(document.pages.map(\.absoluteString), ["https://example.com/", "https://example.com/pricing"])
        XCTAssertTrue(document.sitemaps.isEmpty)
    }

    func testReadsTheSitemapsOutOfAnIndex() {
        let document = Sitemap.parse(index(["https://example.com/pages.xml", "https://example.com/posts.xml"]))
        XCTAssertEqual(document.sitemaps.map(\.lastPathComponent), ["pages.xml", "posts.xml"])
        XCTAssertTrue(document.pages.isEmpty)
    }

    func testImageEntriesAndJunkAreNotPages() {
        let xml = """
        <urlset xmlns="http://www.sitemaps.org/schemas/sitemap/0.9" xmlns:image="http://www.google.com/schemas/sitemap-image/1.1">
          <url><loc><![CDATA[https://example.com/a?x=1&y=2]]></loc>
            <image:image><image:loc>https://example.com/a.png</image:loc></image:image></url>
          <url><loc>mailto:someone@example.com</loc></url>
          <url><loc></loc></url>
        </urlset>
        """
        XCTAssertEqual(Sitemap.parse(Data(xml.utf8)).pages.map(\.absoluteString), ["https://example.com/a?x=1&y=2"])
    }

    func testSomethingThatIsNotASitemapGivesNothing() {
        XCTAssertEqual(Sitemap.parse(Data("<!doctype html><html><body>Not found</body></html>".utf8)), Sitemap.Document())
        XCTAssertEqual(Sitemap.parse(Data()), Sitemap.Document())
    }

    // MARK: Where to look

    func testLooksAtRobotsSitemapsThenTheUsualPlace() {
        let robots = """
        User-agent: *
        Disallow: /admin
        sitemap: https://example.com/sitemap-index.xml
        Sitemap:   https://elsewhere.net/sitemap.xml
        Sitemap: /relative.xml
        """
        let places = Sitemap.places(for: URL(string: "https://example.com/some/page")!, robots: robots)
        XCTAssertEqual(places.map(\.absoluteString), [
            "https://example.com/sitemap-index.xml",
            "https://example.com/relative.xml",
            "https://example.com/sitemap.xml",
        ])
    }

    func testWithNoRobotsFileOnlyTheUsualPlace() {
        XCTAssertEqual(Sitemap.places(for: site).map(\.absoluteString), ["https://example.com/sitemap.xml"])
        // Named in robots.txt and the usual place: asked for once.
        XCTAssertEqual(Sitemap.places(for: site, robots: "Sitemap: https://www.example.com/sitemap.xml").count, 1)
        XCTAssertEqual(Sitemap.robotsFile(for: URL(string: "https://example.com/a/b")!)?.absoluteString, "https://example.com/robots.txt")
    }

    // MARK: Choosing pages

    func testKeepsOwnHostOncEachAndCountsWhatTheLimitDropped() {
        let document = Sitemap.parse(urlset([
            "https://example.com/",
            "https://www.example.com",          // the same page
            "http://example.com/pricing/",
            "https://example.com/pricing",      // the same page
            "https://other.com/",               // someone else's
            "https://blog.example.com/post",    // a subdomain is another host
            "https://example.com/about",
            "https://example.com/contact",
        ]))
        let walk = Sitemap.pages(in: [document], on: site, limit: 3)
        XCTAssertEqual(walk.pages.map(\.absoluteString), ["https://example.com/", "http://example.com/pricing/", "https://example.com/about"])
        XCTAssertEqual(walk.dropped, 1)

        let all = Sitemap.pages(in: [document], on: site)
        XCTAssertEqual(all.pages.count, 4)
        XCTAssertEqual(all.dropped, 0)
    }

    // MARK: The walk, with a made-up site in place of the network

    private func walk(_ files: [String: Data], limit: Int = Sitemap.defaultLimit) async -> (Sitemap.Walk, [String]) {
        var asked: [String] = []
        let walk = await Sitemap.walk(site, limit: limit) { url in
            asked.append(url.absoluteString)
            return files[url.absoluteString]
        }
        return (walk, asked)
    }

    func testWalksAPlainSitemap() async {
        let (walk, asked) = await walk(["https://example.com/sitemap.xml": urlset(["https://example.com/", "https://example.com/a"])])
        XCTAssertEqual(walk.pages.map(\.path), ["/", "/a"])
        XCTAssertEqual(asked, ["https://example.com/robots.txt", "https://example.com/sitemap.xml"])
    }

    func testFollowsAnIndexOneLevelAndNoFurther() async {
        let (walk, asked) = await walk([
            "https://example.com/robots.txt": Data("Sitemap: https://example.com/index.xml".utf8),
            "https://example.com/index.xml": index(["https://example.com/pages.xml", "https://example.com/deeper.xml", "https://cdn.other.com/x.xml"]),
            "https://example.com/pages.xml": urlset(["https://example.com/a", "https://example.com/b"]),
            "https://example.com/deeper.xml": index(["https://example.com/deepest.xml"]),
            "https://example.com/deepest.xml": urlset(["https://example.com/never"]),
        ])
        XCTAssertEqual(walk.pages.map(\.path), ["/a", "/b"])
        XCTAssertFalse(asked.contains("https://example.com/deepest.xml"))
        XCTAssertFalse(asked.contains("https://cdn.other.com/x.xml"))
    }

    func testTheLimitHoldsAcrossSeveralSitemaps() async {
        let (walk, _) = await walk([
            "https://example.com/sitemap.xml": index(["https://example.com/1.xml", "https://example.com/2.xml"]),
            "https://example.com/1.xml": urlset(["https://example.com/a", "https://example.com/b"]),
            "https://example.com/2.xml": urlset(["https://example.com/b", "https://example.com/c", "https://example.com/d"]),
        ], limit: 3)
        XCTAssertEqual(walk.pages.map(\.path), ["/a", "/b", "/c"])
        XCTAssertEqual(walk.dropped, 1)
    }

    func testASiteWithNoSitemapGivesAnEmptyWalk() async {
        let (walk, _) = await walk(["https://example.com/sitemap.xml": Data("<html>404</html>".utf8)])
        XCTAssertEqual(walk, Sitemap.Walk())
    }
}

final class WebShotTests: XCTestCase {
    func testSizesAreTheThreeAgreedWidths() {
        XCTAssertEqual(WebSize.allCases.map { "\($0.width)x\($0.height)" }, ["390x844", "820x1180", "1440x900"])
        XCTAssertEqual(WebSize.list(from: "desktop, phone"), [.phone, .desktop])
        XCTAssertNil(WebSize.list(from: "phone,watch"))
        XCTAssertNil(WebSize.list(from: ""))
        XCTAssertEqual(WebAppearance.both.each, [.light, .dark])
        XCTAssertEqual(WebAppearance.dark.each, [.dark])
    }

    func testATypedAddressBecomesAUrl() {
        XCTAssertEqual(WebShot.address(from: " usedashbar.com ")?.absoluteString, "https://usedashbar.com")
        XCTAssertEqual(WebShot.address(from: "http://localhost:3000/x")?.absoluteString, "http://localhost:3000/x")
        XCTAssertNil(WebShot.address(from: ""))
        XCTAssertNil(WebShot.address(from: "not an address"))
        XCTAssertNil(WebShot.address(from: "file:///etc/passwd"))
        XCTAssertNil(WebShot.address(from: "word"))
    }

    func testFileNamesReadAsLabels() {
        let home = URL(string: "https://www.usedashbar.com/")!
        XCTAssertEqual(WebShot.fileName(for: home, size: .phone), "usedashbar.com – home – phone.png")
        XCTAssertEqual(WebShot.fileName(for: home, size: .desktop, slice: 2), "usedashbar.com – home – desktop – 2.png")
        let post = URL(string: "https://usedashbar.com/blog/first-post/?ref=a")!
        XCTAssertEqual(WebShot.fileName(for: post, size: .tablet, appearance: .light), "usedashbar.com – blog first-post ref=a – tablet – light.png")
        XCTAssertFalse(WebShot.fileName(for: URL(string: "https://a.com/x:y/z")!, size: .phone).contains(":"))
    }

    func testSlicesCoverThePageAndStopAtEight() {
        XCTAssertEqual(WebShot.sliceOffsets(pageHeight: 800, viewportHeight: 844), [0])
        XCTAssertEqual(WebShot.sliceOffsets(pageHeight: 844, viewportHeight: 844), [0])
        // The last slice ends at the foot of the page.
        XCTAssertEqual(WebShot.sliceOffsets(pageHeight: 2000, viewportHeight: 844), [0, 844, 1156])
        XCTAssertEqual(WebShot.sliceOffsets(pageHeight: 19000, viewportHeight: 900), [0, 900, 1800, 2700, 3600, 4500, 5400, 6300])
        XCTAssertEqual(WebShot.sliceOffsets(pageHeight: 3600, viewportHeight: 900), [0, 900, 1800, 2700])
    }
}
