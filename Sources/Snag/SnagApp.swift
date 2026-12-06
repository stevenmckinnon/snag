import AppKit
import SwiftUI
import SnagCore

@main
enum Launcher {
    static func main() {
        // `Snag --mcp` is Snag as an MCP server for a coding agent: no window, JSON-RPC on stdin and stdout.
        if AgentStdio.runIfAsked(CommandLine.arguments) { return }
        // `Snag --render out.png [screenshot…]` draws the window to a PNG without opening it.
        if DevRender.runIfAsked(CommandLine.arguments) { return }
        // `Snag --icon-render out.png` draws the app icon.
        if DevIcon.runIfAsked(CommandLine.arguments) { return }
        // `Snag --dmg-background-render out.png` draws the installer window's background.
        if DevDMGBackground.runIfAsked(CommandLine.arguments) { return }
        // `Snag --sample-render out.png` draws the sample screen he brings on a first visit.
        if DevSample.runIfAsked(CommandLine.arguments) { return }
        // `Snag --inspect screenshot…` runs the real inspection and prints the job sheet.
        if DevInspect.runIfAsked(CommandLine.arguments) { return }
        if DevRecheck.runIfAsked(CommandLine.arguments) { return }
        // `Snag --scorecard cases.json` measures the inspector against faults the owner reported.
        if DevScorecard.runIfAsked(CommandLine.arguments) { return }
        // `Snag --rulings [--run]` marks the inspector against what the owner has decided in the app.
        if DevScorecard.runRulingsIfAsked(CommandLine.arguments) { return }
        // `Snag --web <url>` captures a web page at phone, tablet and desktop sizes.
        if DevWeb.runIfAsked(CommandLine.arguments) { return }
        // `Snag --windows`, `--watch <id>`, `--perch-render out.png`: follow-me, from the terminal.
        if DevWatch.runIfAsked(CommandLine.arguments) { return }
        // Started inside a coding agent's session: hand over to a clean copy that will outlive it.
        if AgentSession.shouldRelaunch(environment: ProcessInfo.processInfo.environment, arguments: CommandLine.arguments,
                                       bundlePath: Bundle.main.bundlePath) {
            let open = AgentSession.opening(Bundle.main.bundlePath, relaunch: true)
            if (try? open.run()) != nil {
                open.waitUntilExit()
                if open.terminationStatus == 0 { return }
            }
        }
        // Settings from before the bundle identifier changed (0.3.0), once.
        SettingsCarryOver.run(bundleID: Bundle.main.bundleIdentifier)
        SnagApp.main()
    }
}

struct SnagApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @StateObject private var model = AppModel()

    var body: some Scene {
        Window("Snag", id: "main") {
            ContentView(model: model)
                .preferredColorScheme(.dark)
        }
        .defaultSize(width: 1180, height: 760)
        // The blueprint runs to the top edge; the header takes the title bar's place.
        .windowStyle(.hiddenTitleBar)
        .windowToolbarStyle(.unified(showsTitle: false))
        .commands {
            CommandGroup(after: .appInfo) { UpdateCommands(updater: .shared) }
            CommandGroup(replacing: .newItem) {
                Button("Add Screenshots…") { model.choose() }.keyboardShortcut("o")
                Button("Capture Running Simulators") { model.captureSimulators() }.keyboardShortcut("k")
                Button("Sign In to a Site…") { WebSignInWindow.show() }
                Button("Sign Out of All Sites") { Task { await WebSession.forget() } }
                Divider()
                Button("Copy Job Sheet") { model.copyJobSheet() }.keyboardShortcut("c", modifiers: [.command, .shift])
                Button("Hand to Claude Code") { model.handToClaude() }.keyboardShortcut("h", modifiers: [.command, .shift])
                Button("Try Failed Screens Again") { model.retryFailed() }
                Button("Stop Watching") { model.stopWatching() }.keyboardShortcut(".", modifiers: [.command])
            }
            CommandGroup(replacing: .help) {
                Button("Show His Sample Screen") { model.showSample() }
                Button("Check Claude Code Is Signed In") { model.checkSetup(asked: true) }
            }
        }

        Settings {
            SettingsView(model: model)
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        // So it gets a Dock icon and a front window when run with `swift run`, not only from the bundle.
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
        // Only does anything in a released copy (UpdatePolicy).
        Updater.shared.start()
    }

    /// Set by the model: true while he's watching a window from his perch.
    @MainActor static var isWatching: () -> Bool = { false }

    /// Closing the window quits Snag, unless he's watching: then he stays on his perch, and clicking
    /// him (or the Dock icon) brings the window back.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        MainActor.assumeIsolated { !Self.isWatching() }
    }
}

/// Draws the main window with made-up findings, for checking the design without driving the app.
enum DevRender {
    @MainActor
    static func render(to output: String, screenshots: [String]) {
        let scratch = FileManager.default.temporaryDirectory.appendingPathComponent("snag-render-\(UUID().uuidString)")
        let model = AppModel(notSnags: NotSnagStore(file: scratch.appendingPathComponent("not-snags.json")),
                             store: JobStore(file: scratch.appendingPathComponent("jobs.json"), legacy: WalkRoundStore(file: scratch.appendingPathComponent("walk-round.json"))), restore: false)
        if !screenshots.isEmpty {
            let samples: [[Snag]] = [
                [
                    Snag(title: "Gap between icon and title", detail: "The title sits far from its icon, so they don't read as one header.", severity: .major, box: Box(x: 0.15, y: 0.36, w: 0.5, h: 0.2)),
                    Snag(title: "Subtitle out of line with title", detail: "The subtitle starts back under the icon. The title and subtitle share no left edge.", severity: .minor, box: Box(x: 0.1, y: 0.6, w: 0.7, h: 0.16)),
                    Snag(title: "Cramped against the bottom edge", detail: "Far less padding below the subtitle than above the title.", severity: .minor, box: Box(x: 0.5, y: 0.8, w: 0.3, h: 0.15), status: .fixed),
                ],
                [],
            ]
            model.round.rooms = screenshots.enumerated().map { index, path in
                var room = Room(imagePath: path, screen: index == 0 ? "iPhone, Settings sources" : "Apple TV, Home", state: .done)
                room.snags = samples[min(index, samples.count - 1)]
                return room
            }
            if model.round.rooms.count > 2 { model.round.rooms[2].state = .inspecting }
            model.selectedRoom = model.round.rooms.first?.id
            model.selectedSnag = model.round.rooms.first?.snags.first?.id
            model.says = SnailLines.found(2, rooms: 1)
        }
        let view = ContentView(model: model)
            .frame(width: 1180, height: 760)
            .environment(\.colorScheme, .dark)
            .environment(\.drawingToImage, true)
        let renderer = ImageRenderer(content: view)
        renderer.scale = 2
        guard let image = renderer.nsImage, let tiff = image.tiffRepresentation,
              let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) else {
            FileHandle.standardError.write(Data("render failed\n".utf8))
            exit(1)
        }
        try? png.write(to: URL(fileURLWithPath: output))
    }

    static func runIfAsked(_ arguments: [String]) -> Bool {
        guard let flag = arguments.firstIndex(of: "--render"), arguments.count > flag + 1 else { return false }
        let output = arguments[flag + 1]
        let shots = Array(arguments.dropFirst(flag + 2))
        MainActor.assumeIsolated { render(to: output, screenshots: shots) }
        return true
    }
}

/// Runs the inspector from the command line: the same call the app makes, without the window.
enum DevInspect {
    static func runIfAsked(_ arguments: [String]) -> Bool {
        guard let flag = arguments.firstIndex(of: "--inspect"), arguments.count > flag + 1 else { return false }
        // An empty argument would mean "this folder", and every image under it would be a paid call.
        // `--house file.md` before `--inspect` gives the inspection those house rules, as a job's would be.
        let house = arguments.firstIndex(of: "--house").flatMap { $0 + 1 < flag ? try? String(contentsOfFile: arguments[$0 + 1], encoding: .utf8) : nil } ?? ""
        let urls = arguments.dropFirst(flag + 1).filter { !$0.isEmpty }.map { URL(fileURLWithPath: $0) }
        let images = ImageFiles.collect(from: Array(urls))
        guard !images.isEmpty, images.count <= 10 else {
            FileHandle.standardError.write(Data("--inspect takes 1 to 10 screenshots; found \(images.count). Each one is a paid Claude Code call.\n".utf8))
            return true
        }
        let done = DispatchSemaphore(value: 0)
        Task.detached {
            var round = WalkRound(rooms: images.map { Room(imagePath: $0.path) })
            let rubric = Rubric(houseRules: house)
            for index in round.rooms.indices {
                do {
                    round.rooms[index].take(try await ClaudeCLI.inspect(imagePath: round.rooms[index].imagePath, rubric: rubric))
                } catch {
                    FileHandle.standardError.write(Data("\(round.rooms[index].label): \(error.localizedDescription)\n".utf8))
                }
            }
            print(JobSheet.markdown(for: round))
            done.signal()
        }
        done.wait()
        return true
    }
}

/// `Snag --recheck <screenshot> "<title>: <detail>" …` asks which of the given snags are still visible.
enum DevRecheck {
    static func runIfAsked(_ arguments: [String]) -> Bool {
        guard let flag = arguments.firstIndex(of: "--recheck"), arguments.count > flag + 2 else { return false }
        let image = arguments[flag + 1]
        let snags = arguments.dropFirst(flag + 2).map { line -> Snag in
            let parts = line.split(separator: ":", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
            return Snag(title: parts.first ?? line, detail: parts.count > 1 ? parts[1] : "", severity: .minor, box: Box(x: 0, y: 0, w: 1, h: 1))
        }
        let done = DispatchSemaphore(value: 0)
        Task.detached {
            do {
                let answer = try await Recheck.ask(imagePath: image, screen: nil, snags: Array(snags))
                print("same screen: \(answer.sameScreen); still there: \(answer.stillThere)")
            } catch {
                FileHandle.standardError.write(Data("\(error.localizedDescription)\n".utf8))
            }
            done.signal()
        }
        done.wait()
        return true
    }
}

/// `Snag --mcp`: answers an agent until it closes stdin.
enum AgentStdio {
    static func runIfAsked(_ arguments: [String]) -> Bool {
        guard arguments.contains("--mcp") else { return false }
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "dev"
        var server = AgentServer(version: version)
        // A request for the app to inspect something needs the app: open it, behind everything, if
        // it isn't answering. Not in a test launch, which keeps its data elsewhere and runs its own.
        let bundle = Bundle.main.bundlePath
        if bundle.hasSuffix(".app"), !AppFolders.isOverridden {
            // With a clean environment: the app must not look like part of this agent's session,
            // or the agent's host kills it when the session ends.
            server.wake = { try? AgentSession.opening(bundle).run() }
        }
        while let line = readLine(strippingNewline: true) {
            guard !line.trimmingCharacters(in: .whitespaces).isEmpty, let reply = server.handle(line: line) else { continue }
            FileHandle.standardOutput.write(Data((reply + "\n").utf8))
        }
        return true
    }
}
