import AppKit
import Sparkle

// Sparkle, behind a small C interface. The app never links this library: `Updater` (in the app)
// loads it with dlopen from Contents/Frameworks, only in a released copy, and only after
// `UpdatePolicy` says updates apply to this run. So `Snag --mcp`, `swift run`, the tests and every
// developer command never load Sparkle.
//
// Everything here runs on the main thread (the app calls in from the main actor, and Sparkle calls
// its delegates on the main thread).

/// Events sent to the app. Raw values are the C interface; keep them in step with `Updater.handle`.
enum BridgeEvent: Int32 {
    /// `canCheckForUpdates` changed; text "1" or "0".
    case canCheckChanged = 1
    /// An update is about to be shown; text is its version ("0.4.0").
    case updateFound = 2
    /// A check finished; text is empty, or the error's description.
    case checkFinished = 3
    /// Asked before relaunching to install: return 1 while he's in the middle of an inspection,
    /// and it is asked again a second later.
    case isBusy = 4
}

typealias BridgeCallback = @convention(c) (Int32, UnsafePointer<CChar>?) -> Int32

@MainActor
final class SparkleBridge: NSObject, SPUUpdaterDelegate {
    static var shared: SparkleBridge?

    private let callback: BridgeCallback
    private var controller: SPUStandardUpdaterController!
    private var observation: NSKeyValueObservation?
    private var waitingToRelaunch: Timer?

    init(callback: BridgeCallback) {
        self.callback = callback
        super.init()
        controller = SPUStandardUpdaterController(startingUpdater: false, updaterDelegate: self, userDriverDelegate: nil)
    }

    var updater: SPUUpdater { controller.updater }

    func start() -> Bool {
        do { try updater.start() } catch { return false }
        observation = updater.observe(\.canCheckForUpdates, options: [.initial, .new]) { [weak self] updater, _ in
            let can = updater.canCheckForUpdates
            MainActor.assumeIsolated { _ = self?.send(.canCheckChanged, can ? "1" : "0") }
        }
        return true
    }

    func checkNow() { controller.checkForUpdates(nil) }

    @discardableResult
    private func send(_ event: BridgeEvent, _ text: String = "") -> Int32 {
        text.withCString { callback(event.rawValue, $0) }
    }

    // MARK: SPUUpdaterDelegate

    nonisolated func updater(_ updater: SPUUpdater, didFindValidUpdate item: SUAppcastItem) {
        let version = item.displayVersionString
        MainActor.assumeIsolated { _ = send(.updateFound, version) }
    }

    nonisolated func updater(_ updater: SPUUpdater, didFinishUpdateCycleFor updateCheck: SPUUpdateCheck, error: (any Error)?) {
        // "You're up to date" arrives as an error too; it isn't one.
        let ns = error.map { $0 as NSError }
        let text = ns.flatMap { $0.domain == SUSparkleErrorDomain && $0.code == Int(SUError.noUpdateError.rawValue) ? nil : $0.localizedDescription } ?? ""
        MainActor.assumeIsolated { _ = send(.checkFinished, text) }
    }

    /// Never cut an inspection short (each is a paid call): the relaunch waits until he's done.
    nonisolated func updater(_ updater: SPUUpdater, shouldPostponeRelaunchForUpdate item: SUAppcastItem,
                             untilInvokingBlock installHandler: @escaping () -> Void) -> Bool {
        MainActor.assumeIsolated {
            guard send(.isBusy) == 1 else { return false }
            waitingToRelaunch = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] timer in
                MainActor.assumeIsolated {
                    guard let self, self.send(.isBusy) != 1 else { return }
                    timer.invalidate()
                    self.waitingToRelaunch = nil
                    installHandler()
                }
            }
            return true
        }
    }
}

// MARK: - The C interface (looked up by name with dlsym; see Updater.swift)

@_cdecl("snag_updates_start")
public func snagUpdatesStart(_ callback: @escaping @convention(c) (Int32, UnsafePointer<CChar>?) -> Int32) -> Bool {
    MainActor.assumeIsolated {
        guard SparkleBridge.shared == nil else { return true }
        let bridge = SparkleBridge(callback: callback)
        guard bridge.start() else { return false }
        SparkleBridge.shared = bridge
        return true
    }
}

@_cdecl("snag_updates_check_now")
public func snagUpdatesCheckNow() {
    MainActor.assumeIsolated { SparkleBridge.shared?.checkNow() }
}

@_cdecl("snag_updates_automatic")
public func snagUpdatesAutomatic() -> Bool {
    MainActor.assumeIsolated { SparkleBridge.shared?.updater.automaticallyChecksForUpdates ?? false }
}

@_cdecl("snag_updates_set_automatic")
public func snagUpdatesSetAutomatic(_ on: Bool) {
    MainActor.assumeIsolated { SparkleBridge.shared?.updater.automaticallyChecksForUpdates = on }
}

/// Seconds since 1970 of the last check, or 0 for never.
@_cdecl("snag_updates_last_check")
public func snagUpdatesLastCheck() -> Double {
    MainActor.assumeIsolated { SparkleBridge.shared?.updater.lastUpdateCheckDate?.timeIntervalSince1970 ?? 0 }
}
