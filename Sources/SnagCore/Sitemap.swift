import Foundation
import Compression

/// Finds a site's pages from its sitemap. Nothing here touches the network: the caller hands in the
/// bytes, or a `fetch` to get them, so all of it can be tested.
public enum Sitemap {
    public static let defaultLimit = 20
    /// An index can list hundreds of sitemaps. This many are read; the rest are left alone.
    static let maxChildSitemaps = 10
    /// A robots.txt can name any number of sitemaps. This many of the site's own are read.
    static let maxRobotsSitemaps = 5
    /// The whole walk, every file, gets this long. After that it uses the pages it has found and says so.
    public static let deadline: TimeInterval = 60

    /// One sitemap file: the pages in a `urlset`, or the sitemaps in a `sitemapindex`.
    public struct Document: Equatable, Sendable {
        public var pages: [URL]
        public var sitemaps: [URL]

        public init(pages: [URL] = [], sitemaps: [URL] = []) {
            self.pages = pages; self.sitemaps = sitemaps
        }
    }

    /// The pages to visit, and what was left out: pages past the limit, pages on other sites, and
    /// sitemaps that weren't read (past `maxChildSitemaps`, on another host, or nested too deep).
    public struct Walk: Equatable, Sendable {
        public var pages: [URL]
        public var dropped: Int
        public var offSite: Int
        public var unreadSitemaps: Int
        /// True when at least one sitemap was found and read, even if none of its pages could be used.
        public var foundSitemap: Bool
        /// The walk ran past `deadline` and stopped reading.
        public var outOfTime: Bool

        public init(pages: [URL] = [], dropped: Int = 0, offSite: Int = 0, unreadSitemaps: Int = 0, foundSitemap: Bool = false,
                    outOfTime: Bool = false) {
            self.pages = pages; self.dropped = dropped; self.offSite = offSite
            self.unreadSitemaps = unreadSitemaps; self.foundSitemap = foundSitemap; self.outOfTime = outOfTime
        }
    }

    /// The most a sitemap file may be, unpacked (the sitemap protocol's own limit). Bigger is cut off.
    public static let maxFileBytes = 50 * 1024 * 1024

    // MARK: Reading

    /// Reads a sitemap, gzipped (`sitemap.xml.gz`) or not.
    public static func parse(_ data: Data) -> Document {
        let data = isGzip(data) ? (gunzip(data) ?? Data()) : data
        let reader = Reader()
        let parser = XMLParser(data: data)
        parser.shouldResolveExternalEntities = false
        parser.delegate = reader
        parser.parse()
        // A file that breaks off half way still gives up the entries before the break.
        return reader.document
    }

    /// `<loc>` directly inside `<url>` is a page; inside `<sitemap>` it is another sitemap.
    /// Image and video entries (`image:loc`) have other names and are skipped.
    private final class Reader: NSObject, XMLParserDelegate {
        var document = Document()
        private var open: [String] = []
        private var text = ""

        func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?, attributes: [String: String] = [:]) {
            open.append(name.lowercased())
            text = ""
        }

        func parser(_ parser: XMLParser, foundCharacters string: String) { text += string }

        func parser(_ parser: XMLParser, foundCDATA block: Data) { text += String(decoding: block, as: UTF8.self) }

        func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
            defer { if !open.isEmpty { open.removeLast() }; text = "" }
            guard open.last == "loc", open.count >= 2,
                  let url = URL(string: text.trimmingCharacters(in: .whitespacesAndNewlines)),
                  url.scheme == "http" || url.scheme == "https" else { return }
            switch open[open.count - 2] {
            case "url": document.pages.append(url)
            case "sitemap": document.sitemaps.append(url)
            default: break
            }
        }
    }

    // MARK: Where to look

    public static func robotsFile(for site: URL) -> URL? {
        URL(string: "/robots.txt", relativeTo: site)?.absoluteURL
    }

    /// Sitemaps the site names in its robots.txt (the first `maxRobotsSitemaps` of them), then the
    /// usual `/sitemap.xml`. Same host only.
    public static func places(for site: URL, robots: String? = nil) -> [URL] {
        var places = Array(ownNamed(in: robots, for: site).prefix(maxRobotsSitemaps))
        if let usual = URL(string: "/sitemap.xml", relativeTo: site)?.absoluteURL { places.append(usual) }
        var seen = Set<String>()
        return places.filter { sameHost($0, site) && seen.insert(key($0)).inserted }
    }

    /// The sitemaps on the site's own host that a robots.txt names, each once.
    private static func ownNamed(in robots: String?, for site: URL) -> [URL] {
        var seen = Set<String>()
        return named(in: robots, for: site).filter { sameHost($0, site) && seen.insert(key($0)).inserted }
    }

    // MARK: Choosing pages

    /// Pages on the site's own host, in the order listed, each once, up to the limit.
    /// With `start`, that page comes first whether the sitemap lists it or not: it is the page the
    /// owner asked for.
    public static func pages(in documents: [Document], on site: URL, limit: Int = defaultLimit, start: URL? = nil) -> Walk {
        var seen = Set<String>()
        var offSite = Set<String>()
        var all: [URL] = []
        if let start, !documents.isEmpty, seen.insert(key(start)).inserted { all.append(start) }
        for page in documents.flatMap(\.pages) {
            if !sameHost(page, site) {
                offSite.insert(page.absoluteString)
            } else if seen.insert(key(page)).inserted {
                all.append(page)
            }
        }
        let kept = Array(all.prefix(max(limit, 0)))
        return Walk(pages: kept, dropped: all.count - kept.count, offSite: offSite.count, foundSitemap: !documents.isEmpty)
    }

    /// Reads the site's sitemaps through `fetch` and follows an index one level down, no further.
    /// `fetch` returns nil for anything it couldn't get. No sitemap gives an empty walk.
    /// `includingSite` puts `site` itself first (see `pages(in:on:limit:start:)`).
    /// The walk stops starting new fetches once `deadline` seconds (by `clock`) have gone by, and
    /// uses what it has.
    public static func walk(_ site: URL, limit: Int = defaultLimit, includingSite: Bool = false, deadline: TimeInterval = deadline,
                            clock: () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
                            fetch: (URL) async -> Data?) async -> Walk {
        let started = clock()
        var outOfTime = false
        /// True once the time is up; from then on nothing more is fetched.
        func late() -> Bool {
            if !outOfTime, clock() - started >= deadline { outOfTime = true }
            return outOfTime
        }
        var robots: String?
        if let file = robotsFile(for: site), let data = await fetch(file) {
            robots = String(decoding: data, as: UTF8.self)
        }
        // Sitemaps robots.txt names on another host are not read, nor more than `maxRobotsSitemaps` of its own.
        var unread = Set(named(in: robots, for: site).filter { !sameHost($0, site) }.map(key)).count
        unread += max(ownNamed(in: robots, for: site).count - maxRobotsSitemaps, 0)
        var documents: [Document] = []
        var read = Set<String>()
        for place in places(for: site, robots: robots) where read.insert(key(place)).inserted {
            if Task.isCancelled || late() { break }
            guard let data = await fetch(place) else { continue }
            let document = parse(data)
            // A page that isn't a sitemap (plenty of sites answer every address with their home page).
            guard document != Document() else { continue }
            documents.append(document)
            let own = document.sitemaps.filter { sameHost($0, site) }
            unread += document.sitemaps.count - own.count
            unread += max(own.count - maxChildSitemaps, 0)
            for child in own.prefix(maxChildSitemaps) where read.insert(key(child)).inserted {
                guard !Task.isCancelled, !late(), let data = await fetch(child) else { unread += 1; continue }
                // Only the pages: an index inside an index is not followed, but it is counted.
                let inner = parse(data)
                unread += inner.sitemaps.count
                if !inner.pages.isEmpty { documents.append(Document(pages: inner.pages)) }
            }
        }
        var walk = pages(in: documents, on: site, limit: limit, start: includingSite ? site : nil)
        walk.unreadSitemaps = unread
        walk.outOfTime = outOfTime
        return walk
    }

    /// What the owner should know about a walk, in words. Empty when there is nothing to say.
    public static func notes(for walk: Walk, site: URL, limit: Int) -> [String] {
        let name = WebShot.site(site)
        let slow = "Reading \(name)'s sitemaps took over \(Int(deadline)) seconds, so Snag stopped there and used the pages it had found."
        guard walk.foundSitemap else {
            if walk.outOfTime {
                return ["Reading \(name)'s sitemaps took over \(Int(deadline)) seconds, so only the page you gave was captured."]
            }
            if walk.unreadSitemaps > 0 {
                return ["\(name)'s sitemap is kept on another site, which Snag doesn't read, so only the page you gave was captured."]
            }
            return ["\(name) has no sitemap Snag could read, so only the page you gave was captured."]
        }
        var notes: [String] = walk.outOfTime ? [slow] : []
        if walk.dropped > 0 {
            notes.append("The sitemap lists \(walk.dropped) more \(walk.dropped == 1 ? "page" : "pages") than the limit of \(limit). \(walk.dropped == 1 ? "It was" : "They were") left out.")
        }
        if walk.offSite > 0 {
            notes.append("The sitemap lists \(walk.offSite) \(walk.offSite == 1 ? "page" : "pages") on other sites. Snag only captures \(name), so \(walk.offSite == 1 ? "it was" : "they were") left out.")
        }
        if walk.unreadSitemaps > 0 {
            notes.append("The sitemap points to \(walk.unreadSitemaps) more \(walk.unreadSitemaps == 1 ? "sitemap" : "sitemaps") that Snag didn't read, so some pages may be missing.")
        }
        return notes
    }

    // MARK: Gzipped sitemaps

    static func isGzip(_ data: Data) -> Bool {
        data.count > 18 && data[data.startIndex] == 0x1f && data[data.startIndex + 1] == 0x8b
    }

    /// Unpacks a gzip file (RFC 1952) with the system's DEFLATE decoder, stopping at `limit` bytes so
    /// a small file that unpacks to gigabytes can't fill the memory. Nil for anything that isn't gzip.
    /// Reads the bytes where they are: no copies of the input.
    static func gunzip(_ data: Data, limit: Int = maxFileBytes) -> Data? {
        data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) -> Data? in
            let bytes = raw.bindMemory(to: UInt8.self)
            guard bytes.count > 18, bytes[0] == 0x1f, bytes[1] == 0x8b, bytes[2] == 8 else { return nil }
            let flags = bytes[3]
            var at = 10
            if flags & 0x04 != 0 {                      // extra field
                guard at + 2 <= bytes.count else { return nil }
                at += 2 + Int(bytes[at]) + Int(bytes[at + 1]) << 8
            }
            for flag: UInt8 in [0x08, 0x10] where flags & flag != 0 {   // file name, comment: zero-ended
                while at < bytes.count, bytes[at] != 0 { at += 1 }
                at += 1
            }
            if flags & 0x02 != 0 { at += 2 }            // header checksum
            guard at < bytes.count - 8 else { return nil }
            return inflate(UnsafeBufferPointer(rebasing: bytes[at..<(bytes.count - 8)]), limit: limit)
        }
    }

    private static func inflate(_ source: UnsafeBufferPointer<UInt8>, limit: Int) -> Data? {
        guard let start = source.baseAddress, !source.isEmpty else { return nil }
        let stream = UnsafeMutablePointer<compression_stream>.allocate(capacity: 1)
        defer { stream.deallocate() }
        guard compression_stream_init(stream, COMPRESSION_STREAM_DECODE, COMPRESSION_ZLIB) == COMPRESSION_STATUS_OK else { return nil }
        defer { compression_stream_destroy(stream) }
        let chunk = 64 * 1024
        let buffer = UnsafeMutablePointer<UInt8>.allocate(capacity: chunk)
        defer { buffer.deallocate() }
        var output = Data()
        stream.pointee.src_ptr = start
        stream.pointee.src_size = source.count
        while true {
            stream.pointee.dst_ptr = buffer
            stream.pointee.dst_size = chunk
            let status = compression_stream_process(stream, Int32(COMPRESSION_STREAM_FINALIZE.rawValue))
            output.append(buffer, count: min(chunk - stream.pointee.dst_size, limit - output.count))
            if output.count >= limit { return output }
            switch status {
            case COMPRESSION_STATUS_OK: continue
            case COMPRESSION_STATUS_END: return output
            default: return output.isEmpty ? nil : output
            }
        }
    }

    /// The sitemaps a robots.txt names, on any host.
    static func named(in robots: String?, for site: URL) -> [URL] {
        var places: [URL] = []
        for line in (robots ?? "").split(whereSeparator: \.isNewline) {
            let line = line.trimmingCharacters(in: .whitespaces)
            guard line.lowercased().hasPrefix("sitemap:"),
                  let url = URL(string: line.dropFirst("sitemap:".count).trimmingCharacters(in: .whitespaces), relativeTo: site)?.absoluteURL,
                  url.scheme == "http" || url.scheme == "https"
            else { continue }
            places.append(url)
        }
        return places
    }

    // MARK: Comparing addresses

    /// `www.example.com` and `example.com` are the same site. A subdomain is not.
    static func sameHost(_ a: URL, _ b: URL) -> Bool {
        guard let a = bareHost(a), let b = bareHost(b) else { return false }
        return a == b
    }

    static func bareHost(_ url: URL) -> String? {
        guard let host = url.host?.lowercased(), !host.isEmpty else { return nil }
        return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
    }

    /// Two addresses with the same key are one page: scheme, `www.`, a trailing slash and a
    /// `#fragment` don't make a different page.
    static func key(_ url: URL) -> String {
        var path = url.path
        while path.hasSuffix("/") { path.removeLast() }
        return (bareHost(url) ?? "") + path + (url.query.map { "?\($0)" } ?? "")
    }
}
