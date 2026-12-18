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
        // One copy at a time on one support folder, or two would save over each other's jobs. A copy
        // that is quitting (an update, a reopen) lets go a moment later, so it is given a few seconds.
        // Taken here, after the clean relaunch above: the copy that hands over never holds it.
        switch InstanceLock.acquire(in: AppFolders.support, wait: 3) {
        case .acquired(let lock):
            instanceLock = lock
        case .held(let pid):
            // Another copy is open on these jobs: bring it forward and go.
            DistributedNotificationCenter.default().postNotificationName(InstanceLock.comeForward, object: AppFolders.support.path,
                                                                         userInfo: nil, deliverImmediately: true)
            if let pid, let other = NSRunningApplication(processIdentifier: pid) { other.activate() }
            return
        case .unavailable:
            break
        }
        // Settings from before the bundle identifier changed (0.3.0), once.
        SettingsCarryOver.run(bundleID: Bundle.main.bundleIdentifier)
        SnagApp.main()
    }

    /// Held for as long as the app runs; the system lets go of it when the process ends.
    nonisolated(unsafe) private static var instanceLock: InstanceLock?
}

/// True when the main window is the one in front. The Snags menu's rulings and the moving about act on
/// its selected snag, so they stand aside in Settings and the sign-in window, whose keys are their own.
struct SnagMainWindowKey: FocusedValueKey {
    typealias Value = Bool
}

extension FocusedValues {
    /// Set by the main window's root view (`.focusedSceneValue(\.snagMainWindow, true)`).
    var snagMainWindow: Bool? {
        get { self[SnagMainWindowKey.self] }
        set { self[SnagMainWindowKey.self] = newValue }
    }
}

struct SnagApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @StateObject private var model = AppModel()
    /// The main window is in front: see `FocusedValues.snagMainWindow`.
    @FocusedValue(\.snagMainWindow) private var mainWindowFocused
    /// The hand-over setting, so the menu says where the snags go.
    @AppStorage("handOverInTerminal") private var handOverInTerminal = false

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
            // Undo and Redo named for what they undo ("Undo Fixed"), from whatever has the keys.
            CommandGroup(replacing: .undoRedo) {
                Button(model.undoMenuTitle) { model.undoFromMenu() }.keyboardShortcut("z")
                    .disabled(!model.canUndo)
                Button(model.redoMenuTitle) { model.redoFromMenu() }.keyboardShortcut("z", modifiers: [.command, .shift])
                    .disabled(!model.canRedo)
            }
            CommandGroup(replacing: .newItem) {
                Button("New Job") { model.newJob() }.keyboardShortcut("n")
                    .disabled(!model.canStartNewJob)
                Divider()
                // ⌃⌘W: ⇧⌘W and ⌥⌘W are the system's own.
                Button("Watch a Window…") { model.watchAWindow() }.keyboardShortcut("w", modifiers: [.command, .control])
                    .disabled(model.sheetIsUp)
                Button("Add Screenshots…") { model.choose() }.keyboardShortcut("o")
                    .disabled(model.sheetIsUp)
                Button("Inspect a Web Page…") { model.inspectAWebPage() }.keyboardShortcut("l")
                    .disabled(model.sheetIsUp)
                Button("Capture Simulators") { model.captureSimulators() }.keyboardShortcut("k")
                    .disabled(model.sheetIsUp)
                Divider()
                Button("Stop Inspecting") { model.stopInspecting() }.keyboardShortcut(".", modifiers: [.command])
                    .disabled(!model.canStopInspecting || model.sheetIsUp)
                Button("Carry On Inspecting") { model.carryOnInspecting() }.keyboardShortcut(".", modifiers: [.command, .shift])
                    .disabled(!model.isHeld)
                Button("Try Failed Screens Again") { model.retryFailed() }
                    .disabled(!model.canRetryFailed)
                Button("Stop Watching") { model.stopWatching() }.keyboardShortcut(".", modifiers: [.command, .option])
                    .disabled(!model.isWatching)
                Divider()
                Button("Copy Snag List as Markdown") { model.copyJobSheet() }.keyboardShortcut("c", modifiers: [.command, .shift])
                    .disabled(!model.canCopySnagList)
                Button(handOverInTerminal ? "Hand to Claude Code" : "Hand to Your Agent") { model.handToClaude() }
                    .keyboardShortcut("h", modifiers: [.command, .shift])
                    .disabled(!model.canCopySnagList)
                Button("Export Report…") { model.exportReport() }
                    .keyboardShortcut("e", modifiers: [.command, .shift])
                    .disabled(!model.canExportReport || model.sheetIsUp)
                Divider()
                Button("Sign In to a Site…") { WebSignInWindow.show() }
                Button("Sign Out of All Sites…") { model.signOutOfEverySite() }
            }
            CommandMenu("Snags") {
                // Only with the main window in front and nothing being typed into: these act on its
                // selected snag, and their keys (⌫, ↩, arrows) belong to any other window or field.
                let off = mainWindowFocused != true || model.sheetIsUp
                Button("Next Snag") { model.selectNextSnag() }.keyboardShortcut("]")
                    .disabled(model.round.openCount == 0 || off)
                Button("Previous Snag") { model.selectPreviousSnag() }.keyboardShortcut("[")
                    .disabled(model.round.openCount == 0 || off)
                Button("Next Screen") { model.selectNextScreen() }.keyboardShortcut(.downArrow)
                    .disabled(!model.canMoveBetweenScreens || off)
                Button("Previous Screen") { model.selectPreviousScreen() }.keyboardShortcut(.upArrow)
                    .disabled(!model.canMoveBetweenScreens || off)
                Divider()
                Button("Fixed") { model.markSelectedFixed() }.keyboardShortcut(.return)
                    .disabled(!model.canMarkSelectedFixed || off)
                Button("Not a Snag") { model.dismissSelected() }.keyboardShortcut(.delete)
                    .disabled(!model.canDismissSelected || off)
                Button("Reopen") { model.reopenSelected() }.keyboardShortcut(.delete, modifiers: [.command, .shift])
                    .disabled(!model.canReopenSelected || off)
                Divider()
                Button("Look Again") { model.lookAgainAtSelected() }.keyboardShortcut("r")
                    .disabled(!model.canLookAgain || off)
                Button("Add a Snag…") { model.startAddingSnag() }.keyboardShortcut("a", modifiers: [.command, .shift])
                    .disabled(!model.canAddSnag || off)
                // ⌥⌘S: ⇧⌘S is Save As.
                Button("Sign Off") { model.signOff() }.keyboardShortcut("s", modifiers: [.command, .option])
                    .disabled(!model.canSignOff || off)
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
    /// Set by the model: stops the calls running and makes the last save.
    @MainActor static var beforeQuit: () -> Void = {}

    func applicationWillTerminate(_ notification: Notification) {
        MainActor.assumeIsolated { Self.beforeQuit() }
    }

    /// Closing the window quits Snag, unless he's watching: then he stays on his perch, and clicking
    /// him (or the Dock icon) brings the window back.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        MainActor.assumeIsolated { !Self.isWatching() }
    }
}

/// Draws the main window with made-up findings, for checking the design without driving the app.
/// `--state held|readonly|dismissed|cost|agent|stop|addsnag|ownersnag|signedoff` puts it in one of the states a real launch reaches
/// only by inspecting, and `--size WxH` sets the window's size. Sample data only: no calls are made.
enum DevRender {
    enum State: String, CaseIterable {
        case held, readonly, dismissed, cost, agent, stop, addsnag, ownersnag, signedoff
    }

    @MainActor
    static func render(to output: String, screenshots: [String], state: State? = nil, size: CGSize = CGSize(width: 1180, height: 760)) {
        let scratch = FileManager.default.temporaryDirectory.appendingPathComponent("snag-render-\(UUID().uuidString)")
        let model = AppModel(notSnags: NotSnagStore(file: scratch.appendingPathComponent("not-snags.json")),
                             store: JobStore(file: scratch.appendingPathComponent("jobs.json"), legacy: WalkRoundStore(file: scratch.appendingPathComponent("walk-round.json"))), restore: false)
        var preview = RenderPreview()
        let draft = SnagDraft()
        if !screenshots.isEmpty {
            var first = [
                Snag(title: "Gap between icon and title", detail: "The title sits far from its icon, so they don't read as one header.", severity: .major, box: Box(x: 0.15, y: 0.36, w: 0.5, h: 0.2), kind: "Spacing"),
                Snag(title: "Subtitle out of line with title", detail: "The subtitle starts back under the icon. The title and subtitle share no left edge.", severity: .minor, box: Box(x: 0.1, y: 0.6, w: 0.7, h: 0.16), kind: "Alignment"),
                Snag(title: "Cramped against the bottom edge", detail: "Far less padding below the subtitle than above the title.", severity: .minor, box: Box(x: 0.5, y: 0.8, w: 0.3, h: 0.15), status: .fixed),
            ]
            switch state {
            case .dismissed:
                first += [
                    Snag(title: "Badge colour differs from the tab bar", detail: "The badge is a lighter red than the tab bar's.", severity: .minor, box: Box(x: 0.7, y: 0.1, w: 0.1, h: 0.05), status: .notASnag),
                    Snag(title: "Chevron sits low in its row", detail: "The chevron's centre is below the label's.", severity: .minor, box: Box(x: 0.85, y: 0.5, w: 0.05, h: 0.05), status: .notASnag),
                ]
                preview.dismissedOpen = true
            case .ownersnag:
                first.append(Snag(title: "Water all button too close to the list", detail: "It sits right under Turn the fern, with less room than between the rows.", severity: .minor,
                                  box: Box.around(x: 0.5, y: 0.78), raisedByOwner: true))
                first.append(Snag(title: "Whole screen feels too bright at night", detail: "", severity: .minor, box: .whole, raisedByOwner: true))
            case .signedoff:
                for index in first.indices { first[index].status = .fixed }
                first[1].status = .notASnag
            case .agent:
                first[0].claim = "Moved the title next to the icon with an 8pt gap."
                first[1].query = "The subtitle is indented on purpose, to line up with the list below it."
            default: break
            }
            // Held and cost states need more than one screen to show the rest waiting.
            let shots = screenshots.count == 1 && (state == .held || state == .cost) ? Array(repeating: screenshots[0], count: 3) : screenshots
            model.round.rooms = shots.enumerated().map { index, path in
                var room = Room(imagePath: path, screen: index == 0 ? "iPhone, Settings sources" : "Apple TV, Home \(index)", state: .done)
                room.snags = index == 0 ? first : []
                return room
            }
            if model.round.rooms.count > 2 { model.round.rooms[2].state = .inspecting }
            model.selectedRoom = model.round.rooms.first?.id
            model.selectedSnag = model.round.rooms.first?.snags.first?.id
            model.says = SnailLines.found(2, rooms: 1)
            switch state {
            case .held:
                for index in model.round.rooms.indices.dropFirst() {
                    model.round.rooms[index].state = .waiting
                    model.round.rooms[index].snags = []
                    model.round.rooms[index].held = true
                }
                model.selectedRoom = model.round.rooms.dropFirst().first?.id
                model.selectedSnag = nil
                model.says = SnailLines.stopped(model.heldCount)
            case .cost:
                for index in model.round.rooms.indices {
                    model.round.rooms[index].state = .waiting
                    model.round.rooms[index].snags = []
                }
                model.selectedSnag = nil
                preview.goAhead = true
                model.says = SnailLines.beforeILook
            case .stop:
                if model.round.rooms.count > 1 { model.round.rooms[1].state = .inspecting }
            case .addsnag:
                if let room = model.round.rooms.first?.id {
                    draft.start(on: room)
                    draft.update(room) {
                        $0.title = "Fern card taller than the others"
                        $0.detail = "Its name sits lower than Monstera and Basil."
                        $0.point = CGPoint(x: 0.82, y: 0.3)
                    }
                }
                model.selectedSnag = nil
            case .ownersnag:
                model.selectedSnag = model.round.rooms.first?.snags.last?.id
            case .signedoff:
                for index in model.round.rooms.indices where model.round.rooms[index].state != .done { model.round.rooms[index].state = .done }
                model.round.signOff = SignOff(at: Date(), counting: model.round)
                model.selectedSnag = nil
                model.says = SnailLines.signedOff
            case .readonly:
                // The model's wording for a newer Snag's jobs file (`AppModel.readOnlyBanner`), copied: it isn't exposed.
                preview.banner = "These jobs were saved by a newer Snag, so nothing you do here is kept and he won't inspect. Update Snag to work on them."
            case .dismissed, .agent, nil:
                break
            }
        }
        let view = ContentView(model: model, draft: draft)
            .frame(width: size.width, height: size.height)
            .clipped()
            .environment(\.colorScheme, .dark)
            .environment(\.drawingToImage, true)
            .environment(\.renderPreview, preview)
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
        var rest = Array(arguments.dropFirst(flag + 2))
        func take(_ name: String) -> String? {
            guard let at = rest.firstIndex(of: name), at + 1 < rest.count else { return nil }
            let value = rest[at + 1]
            rest.removeSubrange(at...(at + 1))
            return value
        }
        var state: State?
        if let word = take("--state") {
            guard let known = State(rawValue: word) else {
                FileHandle.standardError.write(Data("--state takes one of: \(State.allCases.map(\.rawValue).joined(separator: ", "))\n".utf8))
                exit(2)
            }
            state = known
        }
        var size = CGSize(width: 1180, height: 760)
        if let word = take("--size") {
            let parts = word.lowercased().split(separator: "x").compactMap { Double($0) }
            guard parts.count == 2, parts.allSatisfy({ $0 >= 200 && $0 <= 4000 }) else {
                FileHandle.standardError.write(Data("--size takes WxH in points, such as 1180x760\n".utf8))
                exit(2)
            }
            size = CGSize(width: parts[0], height: parts[1])
        }
        MainActor.assumeIsolated { render(to: output, screenshots: rest, state: state, size: size) }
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
            // The sheet is what an agent reads and has no kinds in it; they are listed here to check them.
            for snag in round.rooms.flatMap(\.snags) { print("kind: \(snag.kind ?? "none") | \(snag.title)") }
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
