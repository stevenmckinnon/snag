import AppKit
import SwiftUI
import SnagCore

/// Developer commands for follow-me:
///   Snag --windows                       the windows he could watch
///   Snag --perch-render out.png          the perch in every state, drawn to a PNG
///   Snag --picker-render out.png         the window picker, drawn to a PNG
///   Snag --watch <window id> [--seconds N] [--out folder] [--limit N] [--carry-on S]
///                                        watch a window from the terminal, perch showing. Pictures go
///                                        in `folder` (a temporary folder unless given), never Snag's own.
///                                        `--carry-on S` carries on S seconds after each limit pause.
enum DevWatch {
    static func runIfAsked(_ arguments: [String]) -> Bool {
        if arguments.contains("--windows") {
            MainActor.assumeIsolated { printWindows() }
            return true
        }
        if let output = value(after: "--perch-render", in: arguments) {
            MainActor.assumeIsolated { write(PerchSheet(), to: output) }
            return true
        }
        if let output = value(after: "--picker-render", in: arguments) {
            MainActor.assumeIsolated { write(pickerSample(), to: output) }
            return true
        }
        if let id = value(after: "--watch", in: arguments) {
            guard let number = UInt32(id) else {
                complain("--watch needs a window id. `Snag --windows` lists them.")
                exit(2)
            }
            let seconds = value(after: "--seconds", in: arguments).flatMap(Double.init) ?? 30
            let out = value(after: "--out", in: arguments).map { URL(fileURLWithPath: $0, isDirectory: true) }
                ?? FileManager.default.temporaryDirectory.appendingPathComponent("snag-watch", isDirectory: true)
            let limit = value(after: "--limit", in: arguments).flatMap(Int.init)
            let carryOn = value(after: "--carry-on", in: arguments).flatMap(Double.init)
            MainActor.assumeIsolated { watch(CGWindowID(number), seconds: seconds, into: out, limit: limit, carryOn: carryOn) }
            return true
        }
        return false
    }

    private static func value(after flag: String, in arguments: [String]) -> String? {
        guard let index = arguments.firstIndex(of: flag), arguments.count > index + 1 else { return nil }
        return arguments[index + 1]
    }

    private static func complain(_ line: String) {
        FileHandle.standardError.write(Data((line + "\n").utf8))
    }

    /// Straight out, so lines show up while he's still watching.
    private static func say(_ line: String) {
        FileHandle.standardOutput.write(Data((line + "\n").utf8))
    }

    // MARK: --windows

    @MainActor private static func printWindows() {
        let entries = WindowList.current()
        if entries.isEmpty { say("No windows to watch.") }
        for entry in entries {
            let b = entry.bounds
            let bounds = "\(Int(b.minX)),\(Int(b.minY)) \(Int(b.width))×\(Int(b.height))"
            say("\(entry.id)\t\(entry.app)\t\(entry.title ?? "(no title)")\t\(bounds)")
        }
        if !WindowCapture.hasPermission {
            say("Titles are missing because Screen Recording permission is off.")
        }
    }

    // MARK: --watch

    @MainActor private static func watch(_ id: CGWindowID, seconds: Double, into out: URL, limit: Int?, carryOn: Double?) {
        guard let entry = WindowList.current().first(where: { $0.id == id }) else {
            complain("No pickable window with id \(id). `Snag --windows` lists them.")
            exit(1)
        }
        let app = NSApplication.shared
        // No Dock icon and no stealing the front: the watched app stays in front.
        app.setActivationPolicy(.accessory)

        let watcher = Watcher()
        watcher.automatic = true
        watcher.captureRoot = out
        if let limit { watcher.screenLimit = limit }
        let perch = PerchPanel(watcher: watcher)
        perch.onClick = { say("perch clicked") }
        perch.onPlaced = { spot, covered in
            guard let spot else { return say("perch hidden: no window to sit on") }
            let f = spot.frame
            say("perch \(covered ? "hidden, a window in front covers his spot, which is" : "shown,") \(spot.tucked ? "tucked" : spot.beside ? "beside the window" : "on the top edge") at \(Int(f.minX)),\(Int(f.minY)) \(Int(f.width))×\(Int(f.height))"
                + (watcher.bounds.map { " (window \(Int($0.minX)),\(Int($0.minY)) \(Int($0.width))×\(Int($0.height)), AppKit)" } ?? ""))
        }
        watcher.onNewScreen = { url in
            say("new screen \(watcher.screenCount): \(url.path)")
            // Stand in for an inspection, so the perch's states can be seen.
            watcher.markLooking()
            let count = watcher.screenCount
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
                watcher.markResult(open: count % 3 == 0 ? 0 : count, major: count % 2 == 0)
            }
        }
        watcher.onRevisit = { say("seen before: screen \($0 + 1)") }
        watcher.onStop = { reason in
            say("stopped: \(reason ?? "asked to")")
            app.terminate(nil)
        }
        // Print each pause once, with its reason.
        let pauses = watcher.$state.removeDuplicates().sink { state in
            guard case .paused(let reason) = state else { return }
            say("paused: \(reason)")
            // Read on the next turn: the published value arrives before it's stored.
            DispatchQueue.main.async {
                guard let carryOn, watcher.canCarryOn else { return }
                DispatchQueue.main.asyncAfter(deadline: .now() + carryOn) {
                    say("carrying on")
                    watcher.resume()
                }
            }
        }

        say("watching \(entry.label) (window \(entry.id)) for \(Int(seconds)) seconds, pictures in \(out.path)")
        watcher.start(window: entry)
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds) {
            say("time's up: \(watcher.screenCount) new \(watcher.screenCount == 1 ? "screen" : "screens")")
            pauses.cancel()
            watcher.onStop = nil
            watcher.stop()
            app.terminate(nil)
        }
        withExtendedLifetime(perch) { app.run() }
    }

    // MARK: Renders

    @MainActor private static func write(_ view: some View, to output: String) {
        let renderer = ImageRenderer(content: view.environment(\.colorScheme, .dark).environment(\.drawingToImage, true))
        renderer.scale = 2
        guard let image = renderer.nsImage, let tiff = image.tiffRepresentation,
              let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) else {
            complain("render failed")
            exit(1)
        }
        try? png.write(to: URL(fileURLWithPath: output))
    }

    @MainActor private static func pickerSample() -> some View {
        let entries = [
            WindowList.Entry(id: 1, app: "Simulator", pid: 0, bounds: CGRect(x: 0, y: 0, width: 402, height: 874), title: "iPhone 17 Pro – iOS 26.1"),
            WindowList.Entry(id: 2, app: "Simulator", pid: 0, bounds: CGRect(x: 0, y: 0, width: 960, height: 540), title: "Apple TV 4K"),
            WindowList.Entry(id: 3, app: "Safari", pid: 0, bounds: CGRect(x: 0, y: 0, width: 1280, height: 800), title: "localhost:3000/settings"),
            WindowList.Entry(id: 4, app: "Xcode", pid: 0, bounds: CGRect(x: 0, y: 0, width: 1512, height: 944), title: nil),
        ]
        return HStack(spacing: 24) {
            WindowPickerSheet(entries: entries, allowed: true, onPick: { _ in }, dismiss: {})
                .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
            WindowPickerSheet(entries: [], allowed: false, onPick: { _ in }, dismiss: {})
                .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        }
        .padding(24)
        .background(BlueprintBackground())
    }
}

/// Every perch state side by side, sitting on a stand-in window: once on the blueprint, once on
/// pale paper to check he still reads against a light desktop.
private struct PerchSheet: View {
    private let states: [(String, Watcher.State)] = [
        ("watching", .watching),
        ("looking", .looking),
        ("found, minor", .found(count: 3, major: false)),
        ("found, major", .found(count: 12, major: true)),
        ("clean", .clean),
        ("paused", .paused("Paused after 40 new screens.")),
    ]

    var body: some View {
        VStack(spacing: 0) {
            row(light: false)
            row(light: true)
        }
    }

    private func row(light: Bool) -> some View {
        HStack(alignment: .bottom, spacing: 20) {
            ForEach(states, id: \.0) { name, state in
                VStack(spacing: 8) {
                    VStack(alignment: .trailing, spacing: 0) {
                        PerchView(state: state)
                            .padding(.trailing, PerchPlacement.inset)
                        StandInWindow()
                    }
                    Text(name)
                        .font(Theme.label(10, weight: .semibold))
                        .foregroundStyle(light ? Theme.inkDim : Theme.chalkDim)
                }
            }
        }
        .padding(.horizontal, 28)
        .padding(.top, 24)
        .padding(.bottom, 18)
        .background { if light { Theme.paper } else { BlueprintBackground() } }
    }
}

/// The top of a window: a title bar with its three buttons.
private struct StandInWindow: View {
    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 5) {
                Circle().fill(Theme.major).frame(width: 8, height: 8)
                Circle().fill(Theme.minor).frame(width: 8, height: 8)
                Circle().fill(Theme.fixed).frame(width: 8, height: 8)
                Spacer()
            }
            .padding(.horizontal, 8)
            .frame(height: 20)
            .background(Theme.paperEdge)
            Theme.ink.frame(height: 26)
        }
        .frame(width: 170)
        .clipShape(UnevenRoundedRectangle(topLeadingRadius: 8, topTrailingRadius: 8))
        .overlay(UnevenRoundedRectangle(topLeadingRadius: 8, topTrailingRadius: 8).strokeBorder(Theme.inkDim, lineWidth: 0.5))
    }
}
