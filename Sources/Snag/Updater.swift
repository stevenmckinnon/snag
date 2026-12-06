import AppKit
import SwiftUI
import SnagCore

/// In-app updates, through Sparkle. Sparkle lives in its own library (`SnagUpdates`, in
/// Contents/Frameworks) that this loads with dlopen only when `UpdatePolicy` says this run is the
/// released app someone installed. Every other run never loads it, so it can't check, download or
/// show anything.
///
/// The feed and the public half of the signing key are in Info.plist (scripts/build-app.sh writes
/// them for release builds only). Sparkle keeps its own settings (check automatically, last check)
/// in the app's preferences.
@MainActor
final class Updater: ObservableObject {
    static let shared = Updater()

    /// Decided once, at launch.
    let decision: UpdatePolicy.Decision
    @Published private(set) var canCheck = false
    @Published private(set) var automaticallyChecks = false
    @Published private(set) var lastCheck: Date?
    /// The newest version Sparkle has offered this session.
    @Published private(set) var foundVersion: String?
    @Published private(set) var lastError: String?

    /// Set by the model: true while an inspection is running, so an update waits for it.
    static var isBusy: () -> Bool = { false }

    private var api: API?
    private var started = false

    var isAvailable: Bool { decision.isActive }

    private init() {
        let bundle = Bundle.main
        decision = UpdatePolicy.decide(bundlePath: bundle.bundlePath, info: bundle.infoDictionary ?? [:],
                                       arguments: CommandLine.arguments, isolated: AppFolders.isOverridden)
    }

    static var versionText: String {
        guard let short = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String else { return "Run from source" }
        return "Version \(short)"
    }

    /// Once, after launch. Loads Sparkle and starts its schedule, or does nothing at all.
    func start() {
        guard !started, decision.isActive else { return }
        guard let api = API.load(), api.start(updaterCallback) else {
            lastError = "The updater couldn't be started."
            return
        }
        self.api = api
        started = true
        refresh()
    }

    /// "Check for Updates…": Sparkle's own window takes it from here.
    func checkNow() {
        guard let api, canCheck else { return }
        api.checkNow()
    }

    func setAutomaticallyChecks(_ on: Bool) {
        guard let api else { return }
        api.setAutomatic(on)
        refresh()
    }

    private func refresh() {
        guard let api else { return }
        automaticallyChecks = api.automatic()
        let seconds = api.lastCheck()
        lastCheck = seconds > 0 ? Date(timeIntervalSince1970: seconds) : nil
    }

    /// One line about updates, for Settings.
    var statusLine: String {
        if case .inert(let why) = decision { return "\(why), so it doesn't check for updates." }
        if let foundVersion { return "Version \(foundVersion) is available." }
        if let lastError { return lastError }
        let checked = lastCheck.map { "Last checked \(RelativeDateTimeFormatter().localizedString(for: $0, relativeTo: .now))." } ?? "Not checked yet."
        return (automaticallyChecks ? "Checks once a day. " : "") + checked
    }

    fileprivate func handle(_ event: Int32, _ text: String) -> Int32 {
        switch event {
        case 1: canCheck = text == "1"
        case 2: foundVersion = text
        case 3:
            lastError = text.isEmpty ? nil : text
            refresh()
        case 4: return Self.isBusy() ? 1 : 0
        default: break
        }
        return 0
    }

    /// The C functions exported by `SnagUpdates` (Sources/SnagUpdates/SparkleBridge.swift).
    private struct API {
        typealias Callback = @convention(c) (Int32, UnsafePointer<CChar>?) -> Int32
        let start: @convention(c) (Callback) -> Bool
        let checkNow: @convention(c) () -> Void
        let automatic: @convention(c) () -> Bool
        let setAutomatic: @convention(c) (Bool) -> Void
        let lastCheck: @convention(c) () -> Double

        static func load() -> API? {
            guard let frameworks = Bundle.main.privateFrameworksURL,
                  let handle = dlopen(frameworks.appendingPathComponent("libSnagUpdates.dylib").path, RTLD_NOW | RTLD_LOCAL) else { return nil }
            func symbol<T>(_ name: String, as _: T.Type) -> T? {
                dlsym(handle, name).map { unsafeBitCast($0, to: T.self) }
            }
            guard let start = symbol("snag_updates_start", as: (@convention(c) (Callback) -> Bool).self),
                  let checkNow = symbol("snag_updates_check_now", as: (@convention(c) () -> Void).self),
                  let automatic = symbol("snag_updates_automatic", as: (@convention(c) () -> Bool).self),
                  let setAutomatic = symbol("snag_updates_set_automatic", as: (@convention(c) (Bool) -> Void).self),
                  let lastCheck = symbol("snag_updates_last_check", as: (@convention(c) () -> Double).self)
            else { return nil }
            return API(start: start, checkNow: checkNow, automatic: automatic, setAutomatic: setAutomatic, lastCheck: lastCheck)
        }
    }
}

/// Sparkle calls back on the main thread, through the library's C interface.
private let updaterCallback: @convention(c) (Int32, UnsafePointer<CChar>?) -> Int32 = { event, text in
    let string = text.map { String(cString: $0) } ?? ""
    return MainActor.assumeIsolated { Updater.shared.handle(event, string) }
}

/// The "Check for Updates…" menu item, only in a copy that updates.
@MainActor
struct UpdateCommands: View {
    @ObservedObject var updater: Updater

    var body: some View {
        if updater.isAvailable {
            Button("Check for Updates…") { updater.checkNow() }
                .disabled(!updater.canCheck)
        }
    }
}
