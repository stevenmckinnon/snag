import Foundation

/// The widths a web page is captured at, in CSS points.
public enum WebSize: String, CaseIterable, Codable, Sendable {
    case phone, tablet, desktop

    public var width: Int {
        switch self {
        case .phone: return 390
        case .tablet: return 820
        case .desktop: return 1440
        }
    }

    public var height: Int {
        switch self {
        case .phone: return 844
        case .tablet: return 1180
        case .desktop: return 900
        }
    }

    public var title: String { rawValue.capitalized }

    /// "phone,desktop" → the sizes named, smallest first. Nil if any name is unknown or none is given.
    public static func list(from text: String) -> [WebSize]? {
        let names = text.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces).lowercased() }
        let sizes = names.compactMap(WebSize.init(rawValue:))
        guard !sizes.isEmpty, sizes.count == names.count else { return nil }
        return allCases.filter(sizes.contains)
    }
}

public enum WebAppearance: String, CaseIterable, Codable, Sendable {
    case light, dark, both

    /// The appearances to capture one after the other.
    public var each: [WebAppearance] { self == .both ? [.light, .dark] : [self] }

    public var title: String { rawValue.capitalized }
}

/// Where a web capture came from, kept on its screen so the same view can be taken again after a fix.
public struct WebOrigin: Codable, Equatable, Hashable, Sendable {
    /// The page's full address as it was captured.
    public var url: String
    public var size: WebSize
    public var look: WebAppearance
    /// Which screen down the page, from 1. Nil when the page was captured as one screen.
    public var slice: Int?

    public init(url: String, size: WebSize, look: WebAppearance, slice: Int? = nil) {
        self.url = url; self.size = size; self.look = look; self.slice = slice
    }

    /// For a screen captured before origins were kept, read back from its label
    /// ("usedashbar.com – blog first-post – phone – dark – 2"). The page's query is lost and its look
    /// is taken to be dark, the default, unless the label says. Nil if the label isn't a web capture's.
    public init?(label: String) {
        let parts = label.components(separatedBy: " – ")
        guard parts.count >= 3, parts[0].contains(".") || parts[0].hasPrefix("localhost"), !parts[0].contains(" "),
              let size = WebShot.size(fromLabel: label), let at = parts.firstIndex(where: { $0.hasPrefix(size.rawValue) }), at >= 2 else { return nil }
        let page = parts[1..<at].joined(separator: " – ")
        let path = page == "home" ? "/" : "/" + page.split(separator: " ").joined(separator: "/")
        var look = WebAppearance.dark
        var slice: Int?
        for part in parts[(at + 1)...] {
            let word = String(part.prefix { $0 != " " })
            if let named = WebAppearance(rawValue: word), named != .both { look = named }
            if let number = Int(String(part.prefix(while: \.isNumber))), number > 0 { slice = number }
        }
        self.init(url: "https://\(parts[0])\(path)", size: size, look: look, slice: slice)
    }

    /// The same page on the owner's own machine: the path and query of the captured address, on the
    /// host they gave ("localhost:3000"). Nil if either isn't an address.
    public func address(onLocal local: String) -> URL? {
        guard let base = WebShot.address(from: local), let page = URL(string: url),
              var parts = URLComponents(url: base, resolvingAgainstBaseURL: false) else { return nil }
        parts.percentEncodedPath = page.path.isEmpty ? "/" : (URLComponents(url: page, resolvingAgainstBaseURL: false)?.percentEncodedPath ?? page.path)
        parts.percentEncodedQuery = URLComponents(url: page, resolvingAgainstBaseURL: false)?.percentEncodedQuery
        parts.fragment = nil
        return parts.url
    }

    /// Screens that come from one load of one page: the same address, size and look.
    public var pageKey: String { "\(url)|\(size.rawValue)|\(look.rawValue)|\(slice == nil ? "top" : "whole")" }
}

/// The plain facts of a web capture: what counts as an address, what each file is called, where
/// the slices of a long page start.
public enum WebShot {
    /// Screenshots are twice the point size, like a Retina screen.
    public static let scale = 2
    /// A long page is cut into screens, not kept as one tall image: a model loses detail on those.
    public static let maxSlices = 8

    /// What someone typed, as a web address. "usedashbar.com" becomes "https://usedashbar.com";
    /// "localhost:3000" and other addresses on this Mac or the local network become http, because a
    /// development server rarely has a certificate. Anything that isn't http or https is refused.
    public static func address(from text: String) -> URL? {
        if case .success(let url) = parse(text) { return url }
        return nil
    }

    /// Why `address(from:)` refused what was typed, in words for the sheet. Nil when it is fine.
    public static func addressProblem(_ text: String) -> String? {
        if case .failure(let problem) = parse(text) { return problem.message }
        return nil
    }

    enum AddressProblem: Error, Equatable {
        case empty, notWeb, malformed

        var message: String {
            switch self {
            case .empty: return "Type the address of a web page, like usedashbar.com."
            case .notWeb: return "Snag only opens web pages, with addresses starting http:// or https://."
            case .malformed: return "That isn't a web address. Try something like usedashbar.com."
            }
        }
    }

    static func parse(_ typed: String) -> Result<URL, AddressProblem> {
        let text = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return .failure(.empty) }
        // A scheme someone typed: "javascript:", "file:", "mailto:", "HTTPS://". "localhost:3000" and
        // "example.com:8080" are a host and a port, not a scheme.
        var full = text
        if let colon = text.firstIndex(of: ":") {
            let scheme = text[..<colon].lowercased()
            let rest = text[text.index(after: colon)...]
            let isPort = rest.first?.isNumber == true && !scheme.isEmpty && !rest.hasPrefix("//")
            if !isPort {
                guard scheme == "http" || scheme == "https" else {
                    return .failure(scheme.allSatisfy { $0.isLetter || $0.isNumber || "+-.".contains($0) } && !scheme.isEmpty ? .notWeb : .malformed)
                }
                full = scheme + text[colon...]
            }
        }
        if !full.lowercased().hasPrefix("http://") && !full.lowercased().hasPrefix("https://") {
            full = "https://" + full
        }
        // The host part can't have spaces; spaces further on are written as %20.
        let afterScheme = full[full.range(of: "://")!.upperBound...]
        let hostPart = afterScheme.prefix { $0 != "/" && $0 != "?" && $0 != "#" }
        guard !hostPart.isEmpty, !hostPart.contains(where: \.isWhitespace) else { return .failure(.malformed) }
        guard !full.contains(where: { $0.isNewline || $0 == "\t" }) else { return .failure(.malformed) }
        guard var url = URL(string: full.replacingOccurrences(of: " ", with: "%20")),
              let host = url.host, !host.isEmpty,
              host.contains(".") || host.contains(":") || host.lowercased() == "localhost" else { return .failure(.malformed) }
        if !typed.lowercased().contains("https://"), isLocal(host: host),
           var parts = URLComponents(url: url, resolvingAgainstBaseURL: false) {
            parts.scheme = "http"
            url = parts.url ?? url
        }
        return .success(url)
    }

    /// This Mac or the local network: where a development server lives.
    public static func isLocal(host: String) -> Bool {
        let host = host.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        if host == "localhost" || host.hasSuffix(".localhost") || host.hasSuffix(".local") || host == "::1" { return true }
        let parts = host.split(separator: ".").compactMap { Int($0) }
        guard parts.count == 4, host.split(separator: ".").count == 4 else { return false }
        switch (parts[0], parts[1]) {
        case (127, _), (10, _), (192, 168): return true
        case (172, 16...31): return true
        default: return false
        }
    }

    /// A page anyone on the network can read as it travels: plain http, and not on this Mac.
    public static func isUnencrypted(_ url: URL?) -> Bool {
        guard let url, url.scheme?.lowercased() == "http" else { return false }
        let host = (url.host ?? "").lowercased()
        return !["localhost", "127.0.0.1", "::1", "[::1]"].contains(host) && !host.hasSuffix(".localhost")
    }

    /// "usedashbar.com" for https://www.usedashbar.com/pricing.
    public static func site(_ url: URL) -> String {
        Sitemap.bareHost(url) ?? "page"
    }

    /// "home" for the front page, otherwise the path in words: "/blog/first-post/" → "blog first-post".
    public static func page(_ url: URL) -> String {
        var words = url.path.split(separator: "/").map(String.init)
        if let query = url.query, !query.isEmpty { words.append(query) }
        let name = words.joined(separator: " ")
            .components(separatedBy: CharacterSet(charactersIn: "/:\\\n\r\t")).joined(separator: " ")
            .trimmingCharacters(in: .whitespaces)
        if name.isEmpty { return "home" }
        return name.count > 60 ? String(name.prefix(60)).trimmingCharacters(in: .whitespaces) + "…" : name
    }

    /// The file name is the screen's label in the app, so it reads as words:
    /// "usedashbar.com – pricing – desktop – light – 2.png".
    /// `appearance` is left out when only one was asked for; `slice` when the page fitted one screen.
    public static func fileName(for url: URL, size: WebSize, appearance: WebAppearance? = nil, slice: Int? = nil) -> String {
        var parts = [site(url), page(url), size.rawValue]
        if let appearance { parts.append(appearance.rawValue) }
        if let slice { parts.append(String(slice)) }
        return parts.joined(separator: " – ") + ".png"
    }

    /// The size a web capture was taken at, read back from its label ("usedashbar.com – home – phone – 2").
    /// Nil for a screen that isn't a web capture.
    public static func size(fromLabel label: String) -> WebSize? {
        let parts = label.components(separatedBy: " – ")
        guard parts.count >= 3 else { return nil }
        for part in parts.dropFirst(2) {
            // A second capture of the same screen is named "… – phone (2)".
            let word = part.prefix { $0 != " " }
            if let size = WebSize(rawValue: String(word)) { return size }
        }
        return nil
    }

    /// Roughly what one inspection costs on the owner's Claude Code account, in US cents.
    public static let centsPerScreen = 6

    /// "about 18 cents" or "about $1.44" for this many screens.
    public static func costEstimate(screens: Int) -> String {
        let cents = screens * centsPerScreen
        if cents < 100 { return "about \(cents) cents" }
        return "about $" + String(format: "%d.%02d", cents / 100, cents % 100)
    }

    /// How far down each slice of a page starts. The last one is pulled back so it ends at the foot
    /// of the page, not past it; a page longer than `maxSlices` screens is cut short.
    ///
    /// `coveredAtTop` is the height of a header that stays put as the page scrolls. It sits over the
    /// top of every slice, so each slice starts that much short of the last one's foot and nothing
    /// is lost underneath it. Never more than `maxCover` of the screen is allowed for.
    public static func sliceOffsets(pageHeight: Int, viewportHeight: Int, coveredAtTop: Int = 0) -> [Int] {
        guard viewportHeight > 0, pageHeight > viewportHeight else { return [0] }
        let step = viewportHeight - cover(coveredAtTop, viewportHeight: viewportHeight)
        var offsets = [0]
        while offsets.count < maxSlices, offsets.last! + viewportHeight < pageHeight {
            offsets.append(min(offsets.last! + step, pageHeight - viewportHeight))
        }
        return offsets
    }

    /// True when the slices stop before the foot of the page.
    public static func slicesCutShort(pageHeight: Int, viewportHeight: Int, coveredAtTop: Int = 0) -> Bool {
        let last = sliceOffsets(pageHeight: pageHeight, viewportHeight: viewportHeight, coveredAtTop: coveredAtTop).last ?? 0
        return last + viewportHeight < pageHeight
    }

    /// A header taller than this share of the screen is a page section, not a bar.
    public static let maxCover = 0.4

    static func cover(_ covered: Int, viewportHeight: Int) -> Int {
        min(max(covered, 0), Int(Double(viewportHeight) * maxCover))
    }

    // MARK: When a page can't be captured

    /// What an HTTP error means, for an address that answered with one. Nil for a page that loaded.
    public static func statusProblem(_ status: Int?) -> String? {
        guard let status, status >= 400 else { return nil }
        switch status {
        case 401, 403:
            return "The site wouldn't show this page without signing in (error \(status)). Use Sign in first, then try again."
        case 404, 410:
            return "The site says there's no page at this address (error \(status)). Check the address."
        case 429:
            return "The site is turning away requests for now (error 429). Wait a minute, then try again."
        case 500...599:
            return "The site had a problem of its own (error \(status)). Try again later, or check the site is running."
        default:
            return "The site refused this page (error \(status)). Check the address."
        }
    }

    /// A page that never loaded, in words. `domain` and `code` are the error's; `host` is the site.
    public static func loadProblem(domain: String, code: Int, host: String, detail: String) -> String {
        guard domain == NSURLErrorDomain else { return "Couldn't open the page. \(detail)" }
        switch code {
        case NSURLErrorCannotFindHost, NSURLErrorDNSLookupFailed:
            return "Couldn't find \(host). Check the address."
        case NSURLErrorCannotConnectToHost:
            return "\(host) didn't answer. Check the site is running."
        case NSURLErrorTimedOut:
            return "\(host) took too long to answer. Try again later."
        case NSURLErrorNotConnectedToInternet, NSURLErrorNetworkConnectionLost, NSURLErrorDataNotAllowed:
            return "This Mac isn't online. Connect, then try again."
        case NSURLErrorSecureConnectionFailed, NSURLErrorServerCertificateHasBadDate, NSURLErrorServerCertificateUntrusted,
             NSURLErrorServerCertificateHasUnknownRoot, NSURLErrorServerCertificateNotYetValid, NSURLErrorClientCertificateRejected,
             NSURLErrorClientCertificateRequired:
            return "Couldn't open a secure connection to \(host). If it's a development server, try http:// in front of the address."
        case NSURLErrorAppTransportSecurityRequiresSecureConnection:
            return "\(host) only offers an insecure connection, which macOS won't open here. Try https:// in front of the address."
        case NSURLErrorHTTPTooManyRedirects, NSURLErrorRedirectToNonExistentLocation:
            return "\(host) kept sending Snag from page to page and never settled on one."
        case NSURLErrorUserAuthenticationRequired, NSURLErrorUserCancelledAuthentication:
            return "\(host) asked for a user name and password, which Snag can't type in. Use Sign in first."
        case NSURLErrorBadURL, NSURLErrorUnsupportedURL:
            return "That isn't a web address Snag can open. Check the address."
        default:
            return "Couldn't open \(host). \(detail)"
        }
    }

    /// A note for a page that ended up somewhere other than the address asked for, or nil when it
    /// stayed on the site. Sign-in pages get a pointer to "Sign in first".
    public static func redirectNote(from asked: URL, to landed: URL?) -> String? {
        guard let landed, Sitemap.key(asked) != Sitemap.key(landed) else { return nil }
        let place = ((landed.host ?? "") + landed.path + "/").lowercased()
        let signIn = ["login", "log-in", "signin", "sign-in", "sign_in", "/sso/", "oauth", "/auth/", "accounts."].contains { place.contains($0) }
        if signIn {
            return "it was sent to a sign-in page (\(landed.host ?? "")\(landed.path)), so that is what was captured. Use Sign in first, then try again."
        }
        guard !Sitemap.sameHost(asked, landed) else { return nil }
        return "it was sent on to \(site(landed)), so that is what was captured."
    }
}
