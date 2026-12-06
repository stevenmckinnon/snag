import XCTest
import Compression
@testable import SnagCore

/// The failure paths of web capture: what counts as an address, what an error means, how a long
/// page with a sticky header is cut up, and sitemaps that are missing, huge, nested, gzipped or
/// on another site.
final class WebAddressHardeningTests: XCTestCase {
    func testOnlyWebAddressesAreAccepted() {
        for typed in ["javascript:alert(1)", "file:///etc/passwd", "mailto:me@example.com", "data:text/html,hi", "ftp://example.com", "about:blank"] {
            XCTAssertNil(WebShot.address(from: typed), typed)
            XCTAssertEqual(WebShot.addressProblem(typed), "Snag only opens web pages, with addresses starting http:// or https://.", typed)
        }
        XCTAssertEqual(WebShot.addressProblem("   "), "Type the address of a web page, like usedashbar.com.")
        XCTAssertEqual(WebShot.addressProblem("not an address"), "That isn't a web address. Try something like usedashbar.com.")
        XCTAssertNil(WebShot.address(from: "https://"))
        XCTAssertNil(WebShot.address(from: "//example.com"))
        XCTAssertNil(WebShot.address(from: "exa mple.com"))
        XCTAssertNil(WebShot.addressProblem("usedashbar.com"))
    }

    func testCapitalSchemesAndPortsAreFine() {
        XCTAssertEqual(WebShot.address(from: "HTTPS://Example.com/Page")?.absoluteString, "https://Example.com/Page")
        XCTAssertEqual(WebShot.address(from: "example.com:8080/a")?.absoluteString, "https://example.com:8080/a")
    }

    func testLocalAddressesDefaultToHttp() {
        XCTAssertEqual(WebShot.address(from: "localhost:3000")?.absoluteString, "http://localhost:3000")
        XCTAssertEqual(WebShot.address(from: "127.0.0.1:8000/x")?.absoluteString, "http://127.0.0.1:8000/x")
        XCTAssertEqual(WebShot.address(from: "192.168.1.20")?.absoluteString, "http://192.168.1.20")
        XCTAssertEqual(WebShot.address(from: "mymac.local:5173")?.absoluteString, "http://mymac.local:5173")
        XCTAssertEqual(WebShot.address(from: "http://[::1]:3000/")?.absoluteString, "http://[::1]:3000/")
        // Asked for https outright: kept.
        XCTAssertEqual(WebShot.address(from: "https://localhost:3000")?.absoluteString, "https://localhost:3000")
        // Not local.
        XCTAssertEqual(WebShot.address(from: "172.32.0.1")?.scheme, "https")
        XCTAssertEqual(WebShot.address(from: "8.8.8.8")?.scheme, "https")
    }

    func testSpacesInThePathAndInternationalHosts() {
        XCTAssertEqual(WebShot.address(from: "example.com/a page?q=two words")?.absoluteString, "https://example.com/a%20page?q=two%20words")
        XCTAssertEqual(WebShot.address(from: "bücher.de")?.host, "xn--bcher-kva.de")
    }
}

final class WebFailureMessageTests: XCTestCase {
    func testHttpErrorsSayWhatToDoNext() {
        XCTAssertNil(WebShot.statusProblem(nil))
        XCTAssertNil(WebShot.statusProblem(200))
        XCTAssertNil(WebShot.statusProblem(304))
        XCTAssertTrue(WebShot.statusProblem(404)!.contains("Check the address"))
        XCTAssertTrue(WebShot.statusProblem(401)!.contains("Sign in first"))
        XCTAssertTrue(WebShot.statusProblem(403)!.contains("Sign in first"))
        XCTAssertTrue(WebShot.statusProblem(503)!.contains("error 503"))
        XCTAssertTrue(WebShot.statusProblem(429)!.contains("Wait"))
        XCTAssertTrue(WebShot.statusProblem(418)!.contains("error 418"))
    }

    func testNetworkErrorsArePlain() {
        func say(_ code: Int) -> String { WebShot.loadProblem(domain: NSURLErrorDomain, code: code, host: "example.com", detail: "detail") }
        XCTAssertEqual(say(NSURLErrorCannotFindHost), "Couldn't find example.com. Check the address.")
        XCTAssertEqual(say(NSURLErrorCannotConnectToHost), "example.com didn't answer. Check the site is running.")
        XCTAssertTrue(say(NSURLErrorServerCertificateUntrusted).contains("http://"))
        XCTAssertTrue(say(NSURLErrorNotConnectedToInternet).contains("isn't online"))
        XCTAssertEqual(say(-123456), "Couldn't open example.com. detail")
        XCTAssertEqual(WebShot.loadProblem(domain: "WebKitErrorDomain", code: 1, host: "x", detail: "d"), "Couldn't open the page. d")
    }

    func testRedirectsElsewhereAreNoted() {
        let asked = URL(string: "https://example.com/dashboard")!
        XCTAssertNil(WebShot.redirectNote(from: asked, to: nil))
        XCTAssertNil(WebShot.redirectNote(from: asked, to: URL(string: "https://www.example.com/dashboard/")!))
        // Same site, another page: fine, unless it is a sign-in page.
        XCTAssertNil(WebShot.redirectNote(from: asked, to: URL(string: "https://example.com/dashboard/home")!))
        XCTAssertTrue(WebShot.redirectNote(from: asked, to: URL(string: "https://example.com/login?next=/dashboard")!)!.contains("Sign in first"))
        XCTAssertTrue(WebShot.redirectNote(from: asked, to: URL(string: "https://accounts.google.com/o/oauth2/auth")!)!.contains("sign-in page"))
        XCTAssertEqual(WebShot.redirectNote(from: asked, to: URL(string: "https://other.net/")!), "it was sent on to other.net, so that is what was captured.")
        XCTAssertNil(WebShot.redirectNote(from: asked, to: URL(string: "https://example.com/authors")!))
    }
}

final class WebSliceHardeningTests: XCTestCase {
    func testAStickyHeaderDoesNotHideAStripOfEverySlice() {
        // 120-point header on a phone: each slice starts 120 short of the last one's foot.
        let offsets = WebShot.sliceOffsets(pageHeight: 2544, viewportHeight: 844, coveredAtTop: 120)
        XCTAssertEqual(offsets, [0, 724, 1448, 1700])
        for (a, b) in zip(offsets, offsets.dropFirst()) {
            XCTAssertLessThanOrEqual(b + 120, a + 844, "content under the header at \(b) was seen in the slice before")
        }
        XCTAssertFalse(WebShot.slicesCutShort(pageHeight: 2544, viewportHeight: 844, coveredAtTop: 120))
    }

    func testAHugeFixedThingIsNotTakenForAHeader() {
        // A full-screen overlay would make the step zero; it is capped at 40% of the screen.
        let offsets = WebShot.sliceOffsets(pageHeight: 3000, viewportHeight: 1000, coveredAtTop: 1000)
        XCTAssertEqual(offsets, [0, 600, 1200, 1800, 2000])
        XCTAssertEqual(WebShot.sliceOffsets(pageHeight: 4000, viewportHeight: 1000, coveredAtTop: -50), [0, 1000, 2000, 3000])
    }

    func testShortAndVeryLongPages() {
        XCTAssertEqual(WebShot.sliceOffsets(pageHeight: 300, viewportHeight: 844, coveredAtTop: 80), [0])
        XCTAssertEqual(WebShot.sliceOffsets(pageHeight: 0, viewportHeight: 844), [0])
        XCTAssertFalse(WebShot.slicesCutShort(pageHeight: 300, viewportHeight: 844))
        XCTAssertEqual(WebShot.sliceOffsets(pageHeight: 120_000, viewportHeight: 900).count, WebShot.maxSlices)
        XCTAssertTrue(WebShot.slicesCutShort(pageHeight: 120_000, viewportHeight: 900))
        // Exactly eight screens is not cut short; with a header it is.
        XCTAssertFalse(WebShot.slicesCutShort(pageHeight: 7200, viewportHeight: 900))
        XCTAssertTrue(WebShot.slicesCutShort(pageHeight: 7200, viewportHeight: 900, coveredAtTop: 100))
    }
}

final class SitemapHardeningTests: XCTestCase {
    private let site = URL(string: "https://example.com/pricing")!

    private func urlset(_ locations: [String]) -> Data {
        Data(("<urlset xmlns=\"http://www.sitemaps.org/schemas/sitemap/0.9\">" + locations.map { "<url><loc>\($0)</loc></url>" }.joined() + "</urlset>").utf8)
    }

    private func index(_ locations: [String]) -> Data {
        Data(("<sitemapindex xmlns=\"http://www.sitemaps.org/schemas/sitemap/0.9\">" + locations.map { "<sitemap><loc>\($0)</loc></sitemap>" }.joined() + "</sitemapindex>").utf8)
    }

    private func walk(_ files: [String: Data], limit: Int = 20) async -> Sitemap.Walk {
        await Sitemap.walk(site, limit: limit, includingSite: true) { files[$0.absoluteString] }
    }

    func testTheGivenPageComesFirstAndCountsTowardsTheLimit() async {
        let walk = await walk(["https://example.com/sitemap.xml": urlset(["https://example.com/", "https://example.com/pricing/", "https://example.com/a"])], limit: 2)
        XCTAssertEqual(walk.pages.map(\.path), ["/pricing", "/"])
        XCTAssertEqual(walk.dropped, 1)
    }

    func testNoSitemapIsSaidPlainly() async {
        let walk = await walk(["https://example.com/sitemap.xml": Data("<!doctype html><p>home page</p>".utf8)])
        XCTAssertEqual(walk.pages, [])
        XCTAssertFalse(walk.foundSitemap)
        XCTAssertEqual(Sitemap.notes(for: walk, site: site, limit: 20), ["example.com has no sitemap Snag could read, so only the page you gave was captured."])
    }

    func testASitemapOnAnotherSiteIsSaidPlainly() async {
        let walk = await walk(["https://example.com/robots.txt": Data("Sitemap: https://cdn.other.net/sitemap.xml".utf8)])
        XCTAssertEqual(walk.unreadSitemaps, 1)
        XCTAssertTrue(Sitemap.notes(for: walk, site: site, limit: 20)[0].contains("kept on another site"))
    }

    func testThousandsOfPagesAreCappedAndCounted() async {
        let many = (0..<5000).map { "https://example.com/p\($0)" } + (0..<30).map { "https://other.net/\($0)" }
        let started = Date()
        let walk = await walk(["https://example.com/sitemap.xml": urlset(many)], limit: 20)
        XCTAssertLessThan(Date().timeIntervalSince(started), 5)
        XCTAssertEqual(walk.pages.count, 20)
        XCTAssertEqual(walk.dropped, 5001 - 20)   // the given page was not listed, so 5001 in all
        XCTAssertEqual(walk.offSite, 30)
        let notes = Sitemap.notes(for: walk, site: site, limit: 20)
        XCTAssertEqual(notes.count, 2)
        XCTAssertTrue(notes[0].contains("4981 more pages than the limit of 20"))
        XCTAssertTrue(notes[1].contains("30 pages on other sites"))
    }

    func testNestedAndUnreadSitemapsAreCounted() async {
        var files: [String: Data] = [
            "https://example.com/sitemap.xml": index(["https://example.com/a.xml", "https://example.com/missing.xml", "https://cdn.other.net/x.xml"]
                                                     + (0..<12).map { "https://example.com/c\($0).xml" }),
            "https://example.com/a.xml": index(["https://example.com/deep1.xml", "https://example.com/deep2.xml"]),
        ]
        for i in 0..<12 { files["https://example.com/c\(i).xml"] = urlset(["https://example.com/c\(i)"]) }
        let walk = await walk(files, limit: 50)
        // Read: a.xml (an index: its 2 are counted), missing.xml (failed: 1), c0…c7. Not read: c8…c11 (4), the cdn one (1).
        XCTAssertEqual(walk.unreadSitemaps, 2 + 1 + 4 + 1)
        XCTAssertEqual(walk.pages.map(\.path), ["/pricing"] + (0..<8).map { "/c\($0)" })
        XCTAssertTrue(Sitemap.notes(for: walk, site: site, limit: 50).contains { $0.contains("8 more sitemaps") })
    }

    func testOnlyOffSiteEntriesStillCaptureTheGivenPage() async {
        let walk = await walk(["https://example.com/sitemap.xml": urlset(["https://other.net/a", "https://other.net/b"])])
        XCTAssertEqual(walk.pages.map(\.path), ["/pricing"])
        XCTAssertEqual(Sitemap.notes(for: walk, site: site, limit: 20).count, 1)
    }

    // MARK: Gzip

    /// `gzip` of a two-page urlset, made with Python's gzip module (with a file name in the header).
    private let gzipped = Data(base64Encoded: "H4sICAAAAAAC/3NpdGVtYXAueG1sAH2OQQ7CIBREr9JwgD91qfmlZ0HyY5tAIXyUHl9a3bhxOTPvJcPzHsPwkqJr2iZzodHMlp8lqNShT5tOZqk134DWGulaJbqslMoD6pceFN8SI13N6VoOydtD0+7J7mIOQj5FOMYxMU7qL3r/QfG5ZN+IHbPDsAAAAA==")!

    func testGzippedSitemapsAreRead() async {
        XCTAssertEqual(Sitemap.parse(gzipped).pages.map(\.path), ["/a", "/b"])
        let walk = await walk([
            "https://example.com/robots.txt": Data("Sitemap: https://example.com/sitemap.xml.gz".utf8),
            "https://example.com/sitemap.xml.gz": gzipped,
        ])
        XCTAssertEqual(walk.pages.map(\.path), ["/pricing", "/a", "/b"])
    }

    func testBrokenGzipGivesNothing() {
        XCTAssertNil(Sitemap.gunzip(Data([0x1f, 0x8b, 8, 0] + [UInt8](repeating: 0xff, count: 30))).flatMap { $0.isEmpty ? nil : $0 })
        XCTAssertEqual(Sitemap.parse(Data([0x1f, 0x8b, 8, 0] + [UInt8](repeating: 0, count: 5))), Sitemap.Document())
    }

    func testAGzipBombStopsAtTheLimit() throws {
        // 60 MB of zeros, deflated to a few kilobytes, wrapped as gzip.
        let plain = [UInt8](repeating: 0, count: 60 * 1024 * 1024)
        var packed = [UInt8](repeating: 0, count: 1024 * 1024)
        let size = compression_encode_buffer(&packed, packed.count, plain, plain.count, nil, COMPRESSION_ZLIB)
        XCTAssertGreaterThan(size, 0)
        let gzip = Data([0x1f, 0x8b, 8, 0, 0, 0, 0, 0, 0, 3] + packed.prefix(size) + [0, 0, 0, 0, 0, 0, 0, 0])
        let out = try XCTUnwrap(Sitemap.gunzip(gzip, limit: 1024 * 1024))
        XCTAssertEqual(out.count, 1024 * 1024)
    }
}
