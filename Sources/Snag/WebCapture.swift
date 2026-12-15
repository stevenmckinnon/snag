import AppKit
import WebKit
import SnagCore

/// Where sign-ins are kept: one store, shared by the "Sign in first" window and every capture.
@MainActor
enum WebSession {
    /// The system's default store, kept on disk between launches. A dev run can swap in another
    /// (`--private-session`) so it never touches the owner's sign-ins.
    /// A test launch (`SNAG_SUPPORT_DIR`) gets a store that lasts only as long as the app, so it never
    /// reads or changes the owner's sign-ins.
    static var store: WKWebsiteDataStore = AppFolders.isOverridden ? .nonPersistent() : .default()

    /// Signs out of every site: cookies, local storage, caches, everything the store holds.
    static func forget(in store: WKWebsiteDataStore? = nil) async {
        await (store ?? self.store).removeData(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(), modifiedSince: .distantPast)
    }

    /// The store's cookies, so the sitemap can be read as the signed-in owner too.
    /// Ask first ("Sign out of every site?"), then sign out of every site. True if it did. For File ›
    /// Sign Out of All Sites and the sign-in window's button alike.
    static func askThenForget() async -> Bool {
        let alert = NSAlert()
        alert.messageText = "Sign out of every site?"
        alert.informativeText = "Captures will see sites as a stranger would. You'll have to sign in again."
        alert.addButton(withTitle: "Sign Out")
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else { return false }
        await forget()
        return true
    }

    static func cookies(in store: WKWebsiteDataStore? = nil) async -> [HTTPCookie] {
        await (store ?? self.store).httpCookieStore.allCookies()
    }
}

/// Takes screenshots of web pages with the system's own web view. Nothing to install.
@MainActor
final class WebCapture: NSObject, WKNavigationDelegate {
    struct Request {
        var url: URL
        var sizes: [WebSize] = WebSize.allCases
        var appearance: WebAppearance = .dark
        var wholePage = false
        var everyPage = false
        var pageLimit = Sitemap.defaultLimit
        /// Stop once this many screenshots are taken. Nil: every page, size and slice.
        var limit: Int?
        /// A dated folder is made inside this one.
        var folder: URL = AppFolders.captures
    }

    struct Outcome {
        var files: [URL] = []
        /// Where each file came from, by its path, so the screen can be taken again later.
        var origins: [String: WebOrigin] = [:]
        /// Things the owner should know: a page that timed out, pages the limit left out.
        var notes: [String] = []
    }

    enum Failure: Error, LocalizedError {
        case nothingCaptured(String?)

        var errorDescription: String? {
            switch self {
            case .nothingCaptured(let why): return why ?? "Couldn't capture that page."
            }
        }
    }

    /// A page that is still loading after this long is captured as it stands. One that hasn't
    /// begun to arrive by then is given up on.
    static var loadTimeout: TimeInterval = 20
    /// A script or a snapshot that takes longer than this means the page has locked up.
    static let scriptTimeout: TimeInterval = 5
    static let snapshotTimeout: TimeInterval = 10

    /// Safari's name, so sites serve what they'd serve Safari and not a cut-down page.
    static let browserName = "Version/18.0 Safari/605.1.15"

    private var webView: WKWebView
    private let window: NSWindow
    private let store: WKWebsiteDataStore
    private var loadEnded: ((Load) -> Void)?
    private var status: Int?
    private var committed = false
    private var refused: String?
    /// The navigation started for the page being captured; any earlier one still calling back
    /// (an error page we stopped, a load that timed out) is old news and ignored.
    private var current: WKNavigation?
    private let retired = NSHashTable<WKNavigation>.weakObjects()
    /// Set when the last script got no answer in time: the page's scripts are stuck.
    private var stuck = false

    private enum Load {
        case finished
        case timedOut
        case failed(String)
    }

    /// Why one page couldn't be captured at all; the other sizes of it are not tried.
    private struct PageFailure: Error { var why: String }

    init(store: WKWebsiteDataStore? = nil) {
        let store = store ?? WebSession.store
        self.store = store
        webView = Self.makeWebView(store: store)
        // The web view only draws properly inside a window that is on screen as far as the system
        // is concerned. This one is transparent, behind everything, and ignores the mouse.
        window = NSWindow(contentRect: webView.frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = webView
        window.alphaValue = 0
        window.hasShadow = false
        window.ignoresMouseEvents = true
        window.isExcludedFromWindowsMenu = true
        window.collectionBehavior = [.transient, .ignoresCycle, .stationary]
        super.init()
        webView.navigationDelegate = self
    }

    /// For the dev run's check that nothing is left running after a stop.
    var webViewForChecking: WKWebView { webView }

    private static func makeWebView(store: WKWebsiteDataStore) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        // The shared store, so a sign-in made in the "Sign in first" window holds here.
        configuration.websiteDataStore = store
        configuration.applicationNameForUserAgent = browserName
        return WKWebView(frame: NSRect(x: 0, y: 0, width: 1440, height: 900), configuration: configuration)
    }

    /// Gives up on a page whose scripts have locked up, and starts the next page in a fresh web view.
    private func lockedUp() -> PageFailure {
        replaceWebView()
        return PageFailure(why: "The page stopped responding (its scripts never finished), so it couldn't be captured.")
    }

    /// A page whose scripts locked up keeps its web process busy; the next page gets a fresh one.
    private func replaceWebView() {
        stuck = false
        webView.navigationDelegate = nil
        webView.stopLoading()
        webView = Self.makeWebView(store: store)
        webView.navigationDelegate = self
        window.contentView = webView
    }

    /// Every screen of one page at one size and look, taken afresh from `address`, in page order.
    /// For a look again: `address` is the same page wherever the owner's fix can be seen.
    static func retake(_ origin: WebOrigin, at address: URL, into folder: URL) async throws -> [URL] {
        var request = Request(url: address)
        request.sizes = [origin.size]
        request.appearance = origin.look
        request.wholePage = origin.slice != nil
        request.folder = folder
        return try await WebCapture().run(request).files
    }

    // MARK: The run

    func run(_ request: Request, progress: (String) -> Void = { _ in }, saved: (URL) -> Void = { _ in }) async throws -> Outcome {
        var outcome = Outcome()
        var pages = [request.url]
        if request.everyPage {
            progress("Reading the sitemap for \(WebShot.site(request.url))")
            let session = Self.sitemapSession(cookies: await WebSession.cookies(in: store))
            let walk = await Sitemap.walk(request.url, limit: request.pageLimit, includingSite: true, fetch: Self.fetcher(session))
            session.invalidateAndCancel()
            try Task.checkCancellation()
            if !walk.pages.isEmpty { pages = walk.pages }
            outcome.notes += Sitemap.notes(for: walk, site: request.url, limit: request.pageLimit)
        }

        let stamp = ISO8601DateFormatter().string(from: Date()).replacingOccurrences(of: ":", with: "-")
        // A folder no other capture has: two started in the same second must not share one, or a
        // stopped run could clear away the other's screenshots.
        let folder = WindowRules.sessionFolder(in: request.folder, stamp: stamp) { FileManager.default.fileExists(atPath: $0.path) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        /// Every file this run wrote, so a stop removes those and nothing else.
        var written: [URL] = []
        func discardWritten() {
            written.forEach { try? FileManager.default.removeItem(at: $0) }
        }

        window.orderBack(nil)
        defer {
            webView.stopLoading()
            window.orderOut(nil)
            // Nothing left in it (it failed, or it was stopped): don't leave an empty dated folder.
            if (try? FileManager.default.contentsOfDirectory(atPath: folder.path))?.isEmpty == true {
                try? FileManager.default.removeItem(at: folder)
            }
        }

        let looks = request.appearance.each
        let total = pages.count * request.sizes.count * looks.count
        var step = 0
        var firstProblem: String?
        var budget = CaptureBudget(limit: request.limit)
        pageLoop: for page in pages {
            for size in request.sizes {
                for look in looks {
                    // As many as were wanted: the rest of the pages, sizes and slices aren't taken.
                    if budget.isSpent { break pageLoop }
                    if Task.isCancelled {
                        discardWritten()
                        throw CancellationError()
                    }
                    step += 1
                    let what = "\(WebShot.site(page)), \(WebShot.page(page)), \(size.rawValue)" + (looks.count > 1 ? ", \(look.rawValue)" : "")
                    progress("Capturing \(what) (\(step) of \(total))")
                    do {
                        let files = try await capture(page, label: what, size: size, look: look, named: looks.count > 1 ? look : nil,
                                                      wholePage: request.wholePage, budget: budget, into: folder, notes: &outcome.notes,
                                                      saved: { written.append($0); saved($0) })
                        budget.took(files.count)
                        outcome.files += files
                        for (index, file) in files.enumerated() {
                            outcome.origins[file.standardizedFileURL.path] =
                                WebOrigin(url: page.absoluteString, size: size, look: look, slice: files.count > 1 ? index + 1 : nil)
                        }
                    } catch is CancellationError {
                        // Stopped: what was taken so far is never handed over, so it isn't kept.
                        discardWritten()
                        throw CancellationError()
                    } catch let failure as PageFailure {
                        if Task.isCancelled {
                            discardWritten()
                            throw CancellationError()
                        }
                        // The page itself is the problem (no such host, an error page, no answer):
                        // every other size would fail the same way, so say it once and move on.
                        firstProblem = firstProblem ?? failure.why
                        outcome.notes.append("\(WebShot.site(page)), \(WebShot.page(page)): \(failure.why)")
                        step += request.sizes.count * looks.count - (request.sizes.firstIndex(of: size)! * looks.count + looks.firstIndex(of: look)! + 1)
                        continue pageLoop
                    } catch {
                        firstProblem = firstProblem ?? error.localizedDescription
                        outcome.notes.append("\(what): \(error.localizedDescription)")
                    }
                }
            }
        }
        guard !outcome.files.isEmpty else { throw Failure.nothingCaptured(firstProblem ?? outcome.notes.first) }
        return outcome
    }

    /// One page at one size in one appearance: a single screenshot, or up to `WebShot.maxSlices` going down the page.
    private func capture(_ page: URL, label: String, size: WebSize, look: WebAppearance, named: WebAppearance?, wholePage: Bool,
                         budget: CaptureBudget = CaptureBudget(limit: nil), into folder: URL, notes: inout [String], saved: (URL) -> Void) async throws -> [URL] {
        let frame = NSRect(x: 0, y: 0, width: size.width, height: size.height)
        window.setContentSize(frame.size)
        webView.frame = frame
        // `prefers-color-scheme` follows the view's appearance.
        let appearance = NSAppearance(named: look == .light ? .aqua : .darkAqua)
        window.appearance = appearance
        webView.appearance = appearance

        // Loaded afresh each time: plenty of sites decide their layout and theme once, as they load.
        let result = await load(page)
        try Task.checkCancellation()
        if let refused { throw PageFailure(why: refused) }
        switch result {
        case .finished:
            break
        case .timedOut:
            webView.stopLoading()
            // Nothing arrived at all: a picture of an empty view would only waste an inspection.
            guard committed else {
                throw PageFailure(why: "\(WebShot.site(page)) didn't answer within \(Int(Self.loadTimeout)) seconds. Check the site is running, then try again.")
            }
            notes.append("\(label): still loading after \(Int(Self.loadTimeout)) seconds. Captured what was there.")
        case .failed(let why):
            throw PageFailure(why: why)
        }
        if let problem = WebShot.statusProblem(status) { throw PageFailure(why: problem) }
        if let moved = WebShot.redirectNote(from: page, to: webView.url) { notes.append("\(label): \(moved)") }

        guard await hideScrollBar() else {
            try Task.checkCancellation()
            throw lockedUp()
        }
        let height = await settle(atLeast: 1.0, atMost: 6)
        try Task.checkCancellation()
        if stuck { throw lockedUp() }

        var offsets = [0]
        if wholePage {
            let covered = await coveredAtTop()
            offsets = WebShot.sliceOffsets(pageHeight: height, viewportHeight: size.height, coveredAtTop: covered)
            if WebShot.slicesCutShort(pageHeight: height, viewportHeight: size.height, coveredAtTop: covered) {
                notes.append("\(label): the page is longer than \(WebShot.maxSlices) screens. Captured the first \(WebShot.maxSlices).")
            }
            offsets = budget.fitting(offsets)
        }

        var files: [URL] = []
        var lastScroll: Int?
        for (index, offset) in offsets.enumerated() {
            try Task.checkCancellation()
            if index > 0 {
                // "instant", because a site's smooth scrolling would still be moving when the picture is taken.
                let reached = await script("window.scrollTo({ top: \(offset), left: 0, behavior: 'instant' }); Math.round(window.scrollY)") as? NSNumber
                // A page that scrolls inside a box of its own doesn't move the window: the same
                // picture again would only be a duplicate.
                if let reached = reached?.intValue, reached == lastScroll { break }
                lastScroll = reached?.intValue
                // Things that fade in as they scroll into view need a moment.
                _ = await settle(atLeast: 0.8, atMost: 3)
            } else {
                lastScroll = 0
            }
            var picture = try await snapshot(size)
            if picture.isBlank {
                try await pause(1.5)
                picture = try await snapshot(size)
                if picture.isBlank { notes.append("\(label): the picture came out as one flat colour. The page may not have drawn.") }
            }
            guard let image = picture.cgImage else { continue }
            let name = WebShot.fileName(for: page, size: size, appearance: named, slice: offsets.count > 1 ? index + 1 : nil)
            let file = Self.unused(name, in: folder)
            // Encoded off the main thread: a desktop slice is a large PNG, and there can be hundreds.
            try await Task.detached(priority: .userInitiated) { try ImageFiles.writePNG(image, to: file) }.value
            files.append(file)
            saved(file)
        }
        return files
    }

    // MARK: Loading

    private func load(_ url: URL) async -> Load {
        status = nil
        committed = false
        refused = nil
        if let current { retired.add(current) }
        let result = await waitUpTo(Self.loadTimeout, orElse: Load.timedOut) { end in
            loadEnded = end
            current = webView.load(URLRequest(url: url))
        }
        loadEnded = nil
        return result
    }

    /// Callbacks from another web view, or from a navigation of a page already dealt with, are ignored.
    private func isCurrent(_ view: WKWebView, _ navigation: WKNavigation?) -> Bool {
        guard view === webView else { return false }
        guard let navigation else { return true }
        return !retired.contains(navigation)
    }

    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        guard isCurrent(webView, navigation) else { return }
        committed = true
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        guard isCurrent(webView, navigation) else { return }
        loadEnded?(.finished)
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        failed(webView, navigation, error)
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        failed(webView, navigation, error)
    }

    private func failed(_ view: WKWebView, _ navigation: WKNavigation?, _ error: Error) {
        guard isCurrent(view, navigation) else { return }
        let error = error as NSError
        // A load cut short by the next one (a script redirect, or our own stop) is not the end:
        // the next one finishes or times out. Nor is one we refused below; that is already said.
        if error.domain == NSURLErrorDomain, error.code == NSURLErrorCancelled { return }
        if error.domain == "WebKitErrorDomain", error.code == 102 { return }   // frame load interrupted
        let host = (error.userInfo[NSURLErrorFailingURLErrorKey] as? URL)?.host ?? webView.url?.host ?? "The site"
        loadEnded?(.failed(WebShot.loadProblem(domain: error.domain, code: error.code, host: host, detail: error.localizedDescription)))
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        guard webView === self.webView else { return }
        loadEnded?(.failed("The page crashed while loading."))
    }

    func webView(_ webView: WKWebView, decidePolicyFor response: WKNavigationResponse, decisionHandler: @escaping (WKNavigationResponsePolicy) -> Void) {
        guard response.isForMainFrame, webView === self.webView else { return decisionHandler(.allow) }
        status = (response.response as? HTTPURLResponse)?.statusCode
        // An error page, or a file the web view would download rather than show: stop now rather
        // than wait and then photograph it.
        if let problem = WebShot.statusProblem(status) {
            refused = problem
        } else if !response.canShowMIMEType {
            refused = "That address is a file (\(response.response.mimeType ?? "unknown type")), not a web page."
        }
        if refused != nil {
            decisionHandler(.cancel)
            loadEnded?(.finished)
        } else {
            decisionHandler(.allow)
        }
    }

    // MARK: Waiting for the page to go quiet

    /// Waits until fonts and the pictures in view have arrived and the page has stopped changing
    /// height, but never less than `atLeast` (entrance animations) or more than `atMost`.
    /// Returns the page's height in points.
    private func settle(atLeast: TimeInterval, atMost: TimeInterval) async -> Int {
        let probe = """
        (() => {
          const inView = [...document.images].filter(i => { const r = i.getBoundingClientRect(); return r.width > 0 && r.bottom > 0 && r.top < innerHeight; });
          const body = document.body ? document.body.scrollHeight : 0;
          return {
            ready: document.readyState === 'complete' && (!document.fonts || document.fonts.status === 'loaded') && inView.every(i => i.complete),
            height: Math.max(document.documentElement ? document.documentElement.scrollHeight : 0, body)
          };
        })()
        """
        let started = Date()
        var height = 0
        var steady = 0
        while Date().timeIntervalSince(started) < atMost, !Task.isCancelled {
            try? await pause(0.25)
            let state = await script(probe) as? [String: Any]
            if stuck { break }
            let now = (state?["height"] as? NSNumber)?.intValue ?? 0
            let ready = (state?["ready"] as? Bool) ?? false
            steady = (ready && now == height) ? steady + 1 : 0
            if now > 0 { height = now }
            if steady >= 2, Date().timeIntervalSince(started) >= atLeast { break }
        }
        return height
    }

    /// The height of any bar fixed to the top of the screen (a sticky header), in points.
    private func coveredAtTop() async -> Int {
        let probe = """
        (() => {
          let cover = 0;
          const all = document.body ? document.body.getElementsByTagName('*') : [];
          for (let i = 0; i < all.length && i < 5000; i++) {
            const el = all[i];
            const position = getComputedStyle(el).position;
            if (position !== 'fixed' && position !== 'sticky') continue;
            const r = el.getBoundingClientRect();
            if (r.height > 0 && r.top <= 1 && r.bottom > 0 && r.width >= innerWidth * 0.5) cover = Math.max(cover, r.bottom);
          }
          return Math.round(cover);
        })()
        """
        return (await script(probe) as? NSNumber)?.intValue ?? 0
    }

    /// A permanent scroll bar (a Mac setting) takes 15 points off the page's width and would put a
    /// phone-width page on the wrong side of its breakpoints. Hide it; the page still scrolls.
    /// False when the page doesn't answer: its scripts are stuck.
    private func hideScrollBar() async -> Bool {
        let answer = await script("""
        (() => {
          const rule = 'html::-webkit-scrollbar, body::-webkit-scrollbar { display: none !important; }';
          try {
            const sheet = new CSSStyleSheet();
            sheet.replaceSync(rule);
            document.adoptedStyleSheets = [...document.adoptedStyleSheets, sheet];
          } catch (e) {
            const style = document.createElement('style');
            style.textContent = rule;
            document.documentElement.appendChild(style);
          }
          return true;
        })()
        """)
        return answer != nil
    }

    /// Runs a script in the page. Nil when it fails, or when the page doesn't answer in time.
    private func script(_ source: String) async -> Any? {
        let box: ScriptValue? = await waitUpTo(Self.scriptTimeout, orElse: nil) { end in
            webView.evaluateJavaScript(source) { value, _ in end(ScriptValue(value: value)) }
        }
        stuck = box == nil && !Task.isCancelled
        return box?.value
    }

    /// What a script handed back. Only read on the main actor.
    private struct ScriptValue: @unchecked Sendable { var value: Any? }

    private func pause(_ seconds: TimeInterval) async throws {
        try await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
    }

    /// Starts something that calls back once, and waits for it, but no longer than `seconds` and not
    /// past a cancel: either of those gives `fallback`. Whatever calls back later is ignored.
    private func waitUpTo<T>(_ seconds: TimeInterval, orElse fallback: T, _ start: (@escaping (T) -> Void) -> Void) async -> T {
        let once = Once<T>()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                once.continuation = continuation
                if Task.isCancelled { once.finish(fallback); return }
                start { value in once.finish(value) }
                DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { once.finish(fallback) }
            }
        } onCancel: {
            Task { @MainActor in once.finish(fallback) }
        }
    }

    // MARK: The picture

    /// What is showing now, at exactly twice the point size whatever screen this Mac has.
    private func snapshot(_ size: WebSize) async throws -> NSBitmapImageRep {
        let configuration = WKSnapshotConfiguration()
        configuration.rect = webView.bounds
        // The snapshot comes out at this width times the screen's scale. Ask for whatever makes that 2x.
        let screenScale = max(window.backingScaleFactor, 1)
        configuration.snapshotWidth = NSNumber(value: Double(size.width * WebShot.scale) / Double(screenScale))
        let taken: SnapshotResult = await waitUpTo(Self.snapshotTimeout, orElse: .init(image: nil, error: nil)) { end in
            webView.takeSnapshot(with: configuration) { image, error in end(.init(image: image, error: error)) }
        }
        try Task.checkCancellation()
        guard let image = taken.image else {
            if taken.error == nil { throw lockedUp() }
            throw Failure.nothingCaptured(taken.error.map { "Couldn't take the picture. \($0.localizedDescription)" }
                                          ?? "Couldn't take the picture: the page didn't draw within \(Int(Self.snapshotTimeout)) seconds.")
        }

        let wide = size.width * WebShot.scale, high = size.height * WebShot.scale
        guard let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: wide, pixelsHigh: high, bitsPerSample: 8,
                                            samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
              let context = NSGraphicsContext(bitmapImageRep: bitmap) else {
            throw Failure.nothingCaptured("Couldn't make the picture.")
        }
        bitmap.size = NSSize(width: wide, height: high)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        context.imageInterpolation = .high
        image.draw(in: NSRect(x: 0, y: 0, width: wide, height: high), from: .zero, operation: .copy, fraction: 1)
        NSGraphicsContext.restoreGraphicsState()
        return bitmap
    }

    private struct SnapshotResult: @unchecked Sendable { var image: NSImage?; var error: Error? }

    /// Two captures of the same page in one run don't overwrite each other.
    private static func unused(_ name: String, in folder: URL) -> URL {
        var file = folder.appendingPathComponent(name)
        var count = 2
        while FileManager.default.fileExists(atPath: file.path) {
            let base = (name as NSString).deletingPathExtension
            file = folder.appendingPathComponent("\(base) (\(count)).png")
            count += 1
        }
        return file
    }

    // MARK: Fetching sitemaps

    /// A session carrying the sign-in's cookies, so a sitemap behind a sign-in can be read too.
    /// Nothing is kept: it is ephemeral. Invalidate it once the walk is done.
    private nonisolated static func sitemapSession(cookies: [HTTPCookie]) -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 10
        configuration.timeoutIntervalForResource = 30
        cookies.forEach { configuration.httpCookieStorage?.setCookie($0) }
        return URLSession(configuration: configuration)
    }

    /// The network half of the sitemap walk. Nil for anything that isn't a plain success. Files
    /// bigger than `Sitemap.maxFileBytes` are cut off there.
    private nonisolated static func fetcher(_ session: URLSession) -> @Sendable (URL) async -> Data? {
        { url in
            var request = URLRequest(url: url)
            request.cachePolicy = .reloadIgnoringLocalCacheData
            guard let (bytes, response) = try? await session.bytes(for: request),
                  (response as? HTTPURLResponse)?.statusCode == 200 else { return nil }
            var data = Data()
            do {
                for try await byte in bytes {
                    data.append(byte)
                    if data.count >= Sitemap.maxFileBytes { break }
                }
            } catch {
                return data.isEmpty ? nil : data
            }
            return data
        }
    }
}

/// Resumes a continuation once, whoever gets there first. Main actor only.
@MainActor
private final class Once<T> {
    var continuation: CheckedContinuation<T, Never>?
    private var done = false

    func finish(_ value: T) {
        guard !done, let continuation else { return }
        done = true
        self.continuation = nil
        continuation.resume(returning: value)
    }
}

private extension NSBitmapImageRep {
    /// True when every pixel looked at is the same colour: nothing was drawn. Looks at one pixel in
    /// every four each way, so a short word in a corner still counts as something.
    var isBlank: Bool {
        guard let data = bitmapData, samplesPerPixel >= 3, bitsPerSample == 8, !isPlanar else { return true }
        let stride = 4
        let first = (data[0], data[1], data[2])
        for y in Swift.stride(from: 0, to: pixelsHigh, by: stride) {
            let row = data + y * bytesPerRow
            for x in Swift.stride(from: 0, to: pixelsWide, by: stride) {
                let pixel = row + x * samplesPerPixel
                if (pixel[0], pixel[1], pixel[2]) != first { return false }
            }
        }
        return true
    }
}
