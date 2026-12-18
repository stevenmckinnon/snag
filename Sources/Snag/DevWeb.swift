import AppKit
import SwiftUI
import WebKit
import SnagCore

/// Captures web pages from the command line: the same capture the sheet makes, without the window.
///
///     Snag --web <url> [--out <dir>] [--sizes phone,tablet,desktop] [--appearance light|dark|both]
///                      [--whole-page] [--sitemap] [--limit N]
///                      [--private-session] [--stop-after <seconds>] [--load-timeout <seconds>]
///     Snag --web-forget [--private-session]   signs out of every site, as the sign-in window's button does
///     Snag --web-sheet out.png      draws the capture sheet to a PNG, for checking its design
///
/// `--private-session` keeps cookies in a store of Snag's own for dev runs, not the one the app's
/// sign-in window uses, so trying things out never touches the owner's sign-ins. `--stop-after`
/// cancels the capture part way, as the sheet's Stop button does, and reports how long it took to stop.
enum DevWeb {
    static let usage = "usage: Snag --web <url> [--out <dir>] [--sizes phone,tablet,desktop] [--appearance light|dark|both] [--whole-page] [--sitemap] [--limit N] [--private-session] [--stop-after S] [--load-timeout S]\n       Snag --web-forget [--private-session]\n"

    /// The dev runs' own cookie store (`--private-session`): persistent, but not the app's.
    static let privateSessionID = UUID(uuidString: "5A4C0DE5-0000-4000-8000-000000000D3F")!

    /// When `--stop-after` cancelled the run.
    @MainActor private static var stopAsked: Date?

    struct Options {
        var request: WebCapture.Request
        var privateSession = false
        var stopAfter: TimeInterval?
        var loadTimeout: TimeInterval?
    }

    static func runIfAsked(_ arguments: [String]) -> Bool {
        if let flag = arguments.firstIndex(of: "--web-sheet"), arguments.count > flag + 1 {
            MainActor.assumeIsolated { renderSheet(to: arguments[flag + 1]) }
            return true
        }
        if let flag = arguments.firstIndex(of: "--agents-render"), arguments.count > flag + 1 {
            MainActor.assumeIsolated { renderAgents(to: arguments[flag + 1]) }
            return true
        }
        if let flag = arguments.firstIndex(of: "--house-sheet"), arguments.count > flag + 1 {
            MainActor.assumeIsolated { renderHouseRules(to: arguments[flag + 1]) }
            return true
        }
        // `Snag --house-import DESIGN.md`: the lines an import would add. A long document is one paid call.
        if let flag = arguments.firstIndex(of: "--house-import"), arguments.count > flag + 1 {
            let file = URL(fileURLWithPath: arguments[flag + 1])
            let done = DispatchSemaphore(value: 0)
            Task.detached {
                do {
                    for line in try await HouseRules.importing(file, existing: "") { print(line) }
                } catch {
                    say(error.localizedDescription)
                }
                done.signal()
            }
            done.wait()
            return true
        }
        if arguments.contains("--web-forget") {
            let privateSession = arguments.contains("--private-session")
            MainActor.assumeIsolated {
                NSApplication.shared.setActivationPolicy(.accessory)
                Task { @MainActor in
                    if privateSession { WebSession.store = WKWebsiteDataStore(forIdentifier: privateSessionID) }
                    let before = await WebSession.cookies().count
                    await WebSession.forget()
                    let after = await WebSession.cookies().count
                    say("Signed out of every site: \(before) cookies before, \(after) after.")
                    exit(0)
                }
                NSApplication.shared.run()
            }
            return true
        }
        guard let flag = arguments.firstIndex(of: "--web") else { return false }
        guard let options = options(from: Array(arguments.dropFirst(flag + 1))) else {
            FileHandle.standardError.write(Data(usage.utf8))
            exit(2)
        }
        MainActor.assumeIsolated {
            // A web view needs an app and a running run loop, but not a Dock icon or a window you can see.
            let app = NSApplication.shared
            app.setActivationPolicy(.accessory)
            if options.privateSession { WebSession.store = WKWebsiteDataStore(forIdentifier: privateSessionID) }
            if let timeout = options.loadTimeout { WebCapture.loadTimeout = timeout }
            let job = Task { @MainActor in
                let capture = WebCapture()
                do {
                    let outcome = try await capture.run(options.request, progress: { say($0) }, saved: { file in
                        print(file.path)
                        fflush(stdout)
                    })
                    outcome.notes.forEach { say("note: \($0)") }
                    exit(0)
                } catch is CancellationError {
                    say(String(format: "stopped %.2f s after being asked", Date().timeIntervalSince(stopAsked ?? Date())))
                    // The capture, its web view and its window must all be gone once it has stopped.
                    weak let left = capture.webViewForChecking
                    _ = consume capture
                    try? await Task.sleep(nanoseconds: 500_000_000)
                    say(left == nil ? "web view released" : "web view still alive")
                    exit(3)
                } catch {
                    say(error.localizedDescription)
                    exit(1)
                }
            }
            if let stopAfter = options.stopAfter {
                DispatchQueue.main.asyncAfter(deadline: .now() + stopAfter) {
                    // How long the stop takes is what the sheet's Stop button feels like.
                    stopAsked = Date()
                    say("stopping")
                    job.cancel()
                }
            }
            app.run()
        }
        return true
    }

    /// Progress and notes go to stderr, so stdout is only the saved file paths.
    private static func say(_ line: String) {
        FileHandle.standardError.write(Data((line + "\n").utf8))
    }

    static func request(from arguments: [String]) -> WebCapture.Request? {
        options(from: arguments)?.request
    }

    static func options(from arguments: [String]) -> Options? {
        guard let first = arguments.first else { return nil }
        guard let url = WebShot.address(from: first) else {
            say(WebShot.addressProblem(first) ?? "That isn't a web address.")
            return nil
        }
        var options = Options(request: WebCapture.Request(url: url))
        var rest = arguments.dropFirst()
        while let flag = rest.popFirst() {
            switch flag {
            case "--private-session": options.privateSession = true
            case "--stop-after":
                guard let seconds = rest.popFirst().flatMap(Double.init), seconds >= 0 else { return nil }
                options.stopAfter = seconds
            case "--load-timeout":
                guard let seconds = rest.popFirst().flatMap(Double.init), seconds > 0 else { return nil }
                options.loadTimeout = seconds
            case "--whole-page": options.request.wholePage = true
            case "--sitemap": options.request.everyPage = true
            case "--out":
                guard let path = rest.popFirst() else { return nil }
                options.request.folder = URL(fileURLWithPath: path, isDirectory: true)
            case "--sizes":
                guard let sizes = rest.popFirst().flatMap(WebSize.list(from:)) else { return nil }
                options.request.sizes = sizes
            case "--appearance":
                guard let appearance = rest.popFirst().flatMap(WebAppearance.init(rawValue:)) else { return nil }
                options.request.appearance = appearance
            case "--limit":
                guard let limit = rest.popFirst().flatMap(Int.init), limit > 0 else { return nil }
                options.request.pageLimit = limit
            default:
                return nil
            }
        }
        return options
    }

    /// The house rules sheet empty, with lines just imported, and with more lines than are sent.
    @MainActor
    private static func renderHouseRules(to output: String) {
        let paper = RoundedRectangle(cornerRadius: 10, style: .continuous)
        var job = Job(name: "example.com")
        job.projectFolder = "/tmp"
        let some = "The nav bar is see-through on purpose: content scrolls under it.\nFigures inside the product mockup are sample data.\nCards and buttons share one corner radius."
        let many = (1...24).map { "Rule \($0) about how this app is meant to look." }.joined(separator: "\n")
        let states: [(text: String, note: String?, problem: String?)] = [
            ("", nil, nil),
            (some, "Added 3 from DESIGN.md. Check them, then save.", nil),
            (many, nil, "Couldn't read logo.png as text."),
        ]
        let view = HStack(spacing: 40) {
            ForEach(Array(states.enumerated()), id: \.offset) { _, state in
                HouseRulesSheet(job: job, text: state.text, note: state.note, problem: state.problem, save: { _ in }, dismiss: {})
                    .clipShape(paper)
                    .background(paper.fill(Theme.paper).shadow(color: .black.opacity(0.35), radius: 12, y: 6))
            }
        }
        .frame(width: 1760, height: 560)
        .background(BlueprintBackground())
        .environment(\.drawingToImage, true)
        let renderer = ImageRenderer(content: view)
        renderer.scale = 2
        guard let image = renderer.nsImage, let tiff = image.tiffRepresentation,
              let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) else {
            say("render failed")
            exit(1)
        }
        try? png.write(to: URL(fileURLWithPath: output))
    }

    /// Settings › Agents › Connect an agent, once for every client, in a PNG. Drawn in real windows kept off
    /// screen, because a system form doesn't draw through `ImageRenderer`.
    @MainActor
    private static func renderAgents(to output: String) {
        _ = NSApplication.shared
        let executable = "/Applications/Snag.app/Contents/MacOS/Snag"
        let width: CGFloat = 560, height: CGFloat = 400, columns = 3
        let clients = AgentClient.allCases
        let rows = (clients.count + columns - 1) / columns
        let sheet = NSImage(size: NSSize(width: width * CGFloat(columns), height: height * CGFloat(rows)))
        var windows: [NSWindow] = []
        let panes: [(NSView, NSRect)] = clients.enumerated().map { index, client in
            let form = Form {
                Section("Connect an agent") {
                    AgentConnect(executable: executable, copied: nil, fixed: client, copy: { _ in })
                }
            }
            .formStyle(.grouped)
            .frame(width: width, height: height)
            .preferredColorScheme(.dark)
            let window = NSWindow(contentRect: NSRect(x: -20000, y: -20000, width: width, height: height),
                                  styleMask: [.borderless], backing: .buffered, defer: false)
            window.appearance = NSAppearance(named: .darkAqua)
            let host = NSHostingView(rootView: form)
            window.contentView = host
            window.orderBack(nil)
            host.layoutSubtreeIfNeeded()
            windows.append(window)
            let slot = NSRect(x: width * CGFloat(index % columns), y: height * CGFloat(rows - 1 - index / columns), width: width, height: height)
            return (host, slot)
        }
        RunLoop.main.run(until: Date().addingTimeInterval(0.6))
        sheet.lockFocus()
        NSColor.windowBackgroundColor.setFill()
        NSRect(origin: .zero, size: sheet.size).fill()
        for (view, slot) in panes {
            guard let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { continue }
            view.cacheDisplay(in: view.bounds, to: bitmap)
            bitmap.draw(in: slot)
        }
        sheet.unlockFocus()
        windows.forEach { $0.close() }
        guard let tiff = sheet.tiffRepresentation,
              let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) else {
            say("render failed")
            exit(1)
        }
        try? png.write(to: URL(fileURLWithPath: output))
    }

    /// The sheet before a capture, part-way through one, and after one failed, side by side in a PNG.
    @MainActor
    private static func renderSheet(to output: String) {
        let paper = RoundedRectangle(cornerRadius: 10, style: .continuous)
        let states: [(progress: String?, problem: String?, everything: Bool)] = [
            (nil, nil, false),
            ("Capturing example.com, pricing, tablet (5 of 9)", nil, false),
            (nil, WebShot.loadProblem(domain: NSURLErrorDomain, code: NSURLErrorCannotFindHost, host: "example.con", detail: ""), false),
            // Every option on: the most screenshots one press can make, and what the limit does to it.
            (nil, nil, true),
        ]
        let view = HStack(spacing: 40) {
            ForEach(Array(states.enumerated()), id: \.offset) { _, state in
                WebCaptureSheet(address: "example.com", progress: state.progress, problem: state.problem,
                                appearance: state.everything ? .both : .dark, wholePage: state.everything, everyPage: state.everything,
                                onCaptured: { _, _, _ in nil }, dismiss: {})
                    .clipShape(paper)
                    .background(paper.fill(Theme.paper).shadow(color: .black.opacity(0.35), radius: 12, y: 6))
            }
        }
        .frame(width: 2080, height: 560)
        .background(BlueprintBackground())
        .environment(\.drawingToImage, true)
        let renderer = ImageRenderer(content: view)
        renderer.scale = 2
        guard let image = renderer.nsImage, let tiff = image.tiffRepresentation,
              let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) else {
            say("render failed")
            exit(1)
        }
        try? png.write(to: URL(fileURLWithPath: output))
    }
}
