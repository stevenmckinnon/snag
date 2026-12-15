import AppKit
import SwiftUI
import WebKit
import SnagCore

/// A small browser for signing in to a site before capturing it. It keeps its cookies in the same
/// place the capture reads them from (`WebSession.store`), so signing in here once is enough.
struct WebSignInView: View {
    var done: () -> Void

    @ObservedObject private var browser: WebSignInBrowser
    @State private var typed: String

    init(startingAt start: URL? = nil, done: @escaping () -> Void) {
        self.init(browser: WebSignInBrowser(start: start), done: done)
    }

    init(browser: WebSignInBrowser, done: @escaping () -> Void) {
        self.done = done
        self.browser = browser
        _typed = State(initialValue: browser.webView.url?.absoluteString ?? browser.start?.absoluteString ?? "")
    }

    var body: some View {
        VStack(spacing: 0) {
            bar
            if WebShot.isUnencrypted(URL(string: browser.address)) {
                Text("This page isn't secure (http): anything you type here can be read on the network.")
                    .font(Theme.body(12, weight: .medium))
                    .foregroundStyle(Theme.major)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 12)
                    .padding(.bottom, 8)
            }
            Divider().overlay(Theme.rule)
            WebSignInPage(webView: browser.webView)
                .frame(minWidth: 480, minHeight: 360)
            Divider().overlay(Theme.rule)
            footer
        }
        .background(Theme.paper)
        .environment(\.colorScheme, .light)
        // Follow the page as sign-in sends it from address to address.
        .onChange(of: browser.address) { _, address in typed = address }
    }

    private var bar: some View {
        HStack(spacing: 8) {
            Button("Back", systemImage: "chevron.left") { browser.webView.goBack() }
                .labelStyle(.iconOnly)
                .buttonStyle(PaperButtonStyle(prominent: false))
                .disabled(!browser.canGoBack)
                .help("Go back a page")
            TextField("Address of the site to sign in to", text: $typed)
                .textFieldStyle(.plain)
                .font(Theme.body(13))
                .foregroundStyle(Theme.ink)
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .background(Theme.ink.opacity(0.05), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(Theme.ink.opacity(0.18), lineWidth: 1))
                .onSubmit { browser.open(typed) }
                .accessibilityLabel("Web address")
            Button("Go") { browser.open(typed) }
                .buttonStyle(PaperButtonStyle(prominent: false))
                .disabled(WebShot.address(from: typed) == nil)
        }
        .padding(10)
    }

    private var footer: some View {
        HStack(spacing: 12) {
            Text(browser.problem ?? browser.said ?? "Sign in as you would in a browser, then press Done. Snag stays signed in for later captures.")
                .font(Theme.body(12))
                .foregroundStyle(browser.problem == nil ? Theme.inkDim : Theme.major)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            Button("Sign out of all sites…") { Task { await browser.signOutEverywhere() } }
                .buttonStyle(PaperButtonStyle(prominent: false))
                .disabled(browser.signingOut)
                .help("Forget every sign-in, cookie and stored page data Snag holds. Later captures see sites as a stranger would.")
            Button("Done", action: done)
                .buttonStyle(PaperButtonStyle(prominent: true))
                .keyboardShortcut(.defaultAction)
        }
        .padding(12)
    }
}

/// The web view behind the sign-in window, and what its address bar needs to know about it.
@MainActor
final class WebSignInBrowser: NSObject, ObservableObject, WKNavigationDelegate, WKUIDelegate {
    let webView: WKWebView
    let start: URL?
    @Published var address = ""
    @Published var canGoBack = false
    @Published var problem: String?
    /// What just happened, when it isn't a problem: "Signed out of every site."
    @Published var said: String?
    @Published var signingOut = false
    /// "Sign in with…" windows a page opened, kept until they close.
    private var popups: [NSWindow] = []
    /// Each pop-up's close observer, removed when it closes.
    private var popupObservers: [ObjectIdentifier: NSObjectProtocol] = [:]

    init(start: URL?) {
        self.start = start
        let configuration = WKWebViewConfiguration()
        // The same store the capture uses. It is kept on disk between launches.
        configuration.websiteDataStore = WebSession.store
        configuration.applicationNameForUserAgent = WebCapture.browserName
        webView = WKWebView(frame: .zero, configuration: configuration)
        super.init()
        webView.navigationDelegate = self
        webView.uiDelegate = self
        webView.allowsBackForwardNavigationGestures = true
        if let start { webView.load(URLRequest(url: start)) }
    }

    func open(_ typed: String) {
        guard let url = WebShot.address(from: typed) else {
            problem = WebShot.addressProblem(typed)
            return
        }
        open(url)
    }

    func open(_ url: URL) {
        problem = nil
        said = nil
        webView.load(URLRequest(url: url))
    }

    /// Asks first, then forgets every sign-in in the shared store and reloads the page so it shows signed out.
    func signOutEverywhere() async {
        signingOut = true
        defer { signingOut = false }
        guard await WebSession.askThenForget() else { return }
        problem = nil
        said = "Signed out of every site. Captures now see sites as a stranger would."
        if webView.url != nil { webView.reload() }
    }

    private func refresh() {
        address = webView.url?.absoluteString ?? address
        canGoBack = webView.canGoBack
    }

    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        guard webView === self.webView else { return }
        problem = nil
        refresh()
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        guard webView === self.webView else { return }
        refresh()
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        failed(webView, error)
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        failed(webView, error)
    }

    private func failed(_ view: WKWebView, _ error: Error) {
        guard view === webView else { return }
        let error = error as NSError
        // Sign-in pages redirect a lot; a load cut short by the next one is not a failure. Nor is a
        // download (102), which the web view refuses on its own.
        if error.domain == NSURLErrorDomain, error.code == NSURLErrorCancelled { return }
        if error.domain == "WebKitErrorDomain", error.code == 102 { return }
        let host = (error.userInfo[NSURLErrorFailingURLErrorKey] as? URL)?.host ?? webView.url?.host ?? "The site"
        problem = WebShot.loadProblem(domain: error.domain, code: error.code, host: host, detail: error.localizedDescription)
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        guard webView === self.webView else { return }
        problem = "The page crashed. Press Go to load it again."
    }

    /// "Sign in with…" buttons often open a window of their own and talk back to this page when the
    /// sign-in is done, so they get a real window, made from the configuration WebKit hands over
    /// (which keeps them in the same store and lets them reach the page that opened them).
    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration, for action: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        let width = windowFeatures.width?.doubleValue ?? 520
        let height = windowFeatures.height?.doubleValue ?? 640
        let popup = WKWebView(frame: NSRect(x: 0, y: 0, width: width, height: height), configuration: configuration)
        popup.uiDelegate = self
        let window = NSWindow(contentRect: popup.frame, styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        window.title = action.request.url?.host ?? "Sign in"
        window.isReleasedWhenClosed = false
        window.contentView = popup
        window.center()
        window.makeKeyAndOrderFront(nil)
        popups.append(window)
        popupObservers[ObjectIdentifier(window)] = NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: window, queue: .main) { [weak self] note in
            MainActor.assumeIsolated {
                guard let self, let window = note.object as? NSWindow else { return }
                self.popups.removeAll { $0 === window }
                if let observer = self.popupObservers.removeValue(forKey: ObjectIdentifier(window)) {
                    NotificationCenter.default.removeObserver(observer)
                }
            }
        }
        return popup
    }

    /// The sign-in window is closing: its pop-ups go with it.
    func closePopups() {
        for window in popups { window.close() }
        popups = []
        popupObservers.values.forEach { NotificationCenter.default.removeObserver($0) }
        popupObservers = [:]
    }

    /// The sign-in window's script closed itself (`window.close()`): close its window.
    func webViewDidClose(_ webView: WKWebView) {
        popups.first { $0.contentView === webView }?.close()
    }
}

private struct WebSignInPage: NSViewRepresentable {
    let webView: WKWebView

    func makeNSView(context: Context) -> WKWebView { webView }
    func updateNSView(_ view: WKWebView, context: Context) {}
}

/// Opens the sign-in browser in a window of its own, beside whatever is on screen.
@MainActor
enum WebSignInWindow {
    private static var window: NSWindow?

    private static var browser: WebSignInBrowser?
    private static var closing: NSObjectProtocol?

    static func show(startingAt start: URL? = nil) {
        // One at a time: a second press brings the first window forward, at the new site if one was given.
        if let window, window.isVisible {
            if let start, let browser, browser.webView.url.map(WebShot.site) != WebShot.site(start) { browser.open(start) }
            window.makeKeyAndOrderFront(nil)
            return
        }
        let browser = WebSignInBrowser(start: start)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 700),
                              styleMask: [.titled, .closable, .resizable, .miniaturizable], backing: .buffered, defer: false)
        window.title = "Sign in first"
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: WebSignInView(browser: browser, done: { [weak window] in window?.close() }))
        self.browser = browser
        if let closing { NotificationCenter.default.removeObserver(closing) }
        closing = NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: window, queue: .main) { _ in
            MainActor.assumeIsolated {
                browser.closePopups()
                if let closing { NotificationCenter.default.removeObserver(closing) }
                closing = nil
            }
        }
        window.center()
        window.makeKeyAndOrderFront(nil)
        self.window = window
    }
}
