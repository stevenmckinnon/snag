import AppKit
import CoreGraphics
import SnagCore

/// The windows on screen that the owner could ask the snail to watch.
enum WindowList {
    struct Entry: Identifiable, Equatable {
        var id: CGWindowID
        var app: String
        var pid: pid_t
        /// In the window server's coordinates: origin at the top-left of the main screen, y down.
        var bounds: CGRect
        /// Nil without Screen Recording permission, or when the window has no title.
        var title: String?

        var isSimulator: Bool { app == "Simulator" }

        /// "Simulator, iPhone 16 Pro" or just the app's name.
        var label: String {
            guard let title, !title.isEmpty, title != app else { return app }
            return "\(app), \(title)"
        }
    }

    /// Where a window is right now.
    enum Whereabouts: Equatable {
        case onScreen(CGRect)
        /// Minimised, hidden, or on another Space.
        case hidden
        case closed
    }

    /// The names Snag's own windows are listed under, whichever copy of Snag owns them.
    static let ownNames: Set<String> = {
        var names: Set<String> = ["Snag", ProcessInfo.processInfo.processName]
        if let name = Bundle.main.object(forInfoDictionaryKey: "CFBundleName") as? String { names.insert(name) }
        return names
    }()

    /// Pickable windows: Simulator first, then the app in front, then front to back.
    static func current() -> [Entry] {
        let options: CGWindowListOption = [.optionOnScreenOnly, .excludeDesktopElements]
        let listing = (CGWindowListCopyWindowInfo(options, kCGNullWindowID) as? [[String: Any]]) ?? []
        let entries = listing.compactMap(entry)
        let front = NSWorkspace.shared.frontmostApplication?.processIdentifier
        func rank(_ entry: Entry) -> Int {
            entry.isSimulator ? 0 : (entry.pid == front ? 1 : 2)
        }
        // The listing is already front to back; keep that order within each rank.
        return entries.enumerated()
            .sorted { (rank($0.element), $0.offset) < (rank($1.element), $1.offset) }
            .map(\.element)
    }

    /// One window by id, for following it as it moves.
    static func whereabouts(of id: CGWindowID) -> Whereabouts {
        // Not `CGWindowListCopyWindowInfo(.optionIncludingWindow, id)`: that leaves the window out
        // altogether once it's off screen, so minimising it, hiding its app or switching Space looked
        // exactly like closing it. A description by id still lists it, with "on screen" false.
        var value = UnsafeRawPointer(bitPattern: UInt(id))
        guard let ids = CFArrayCreate(nil, &value, 1, nil),
              let info = (CGWindowListCreateDescriptionFromArray(ids) as? [[String: Any]])?.first,
              let bounds = bounds(of: info) else { return .closed }
        let onScreen = info[kCGWindowIsOnscreen as String] as? Bool ?? false
        return onScreen ? .onScreen(bounds) : .hidden
    }

    /// The frames of ordinary windows in front of this one (Snag's own included, the perch not),
    /// in the window server's coordinates.
    static func inFront(of id: CGWindowID) -> [CGRect] {
        let listing = (CGWindowListCopyWindowInfo([.optionOnScreenAboveWindow, .excludeDesktopElements], id) as? [[String: Any]]) ?? []
        return listing.compactMap { info in
            guard (info[kCGWindowLayer as String] as? Int) == 0,
                  (info[kCGWindowAlpha as String] as? Double ?? 1) > 0.05 else { return nil }
            return bounds(of: info)
        }
    }

    /// Whether the app that owned a window is still running.
    static func isRunning(_ pid: pid_t) -> Bool {
        if let app = NSRunningApplication(processIdentifier: pid), app.isTerminated { return false }
        return kill(pid, 0) == 0 || errno != ESRCH
    }

    /// Nil for anything that isn't an ordinary window of another app: menu bar items, overlays,
    /// invisible windows, palettes, and Snag's own windows and perch.
    private static func entry(_ info: [String: Any]) -> Entry? {
        guard let id = info[kCGWindowNumber as String] as? CGWindowID,
              let pid = info[kCGWindowOwnerPID as String] as? pid_t,
              let app = info[kCGWindowOwnerName as String] as? String,
              let bounds = bounds(of: info),
              WindowRules.isPickable(app: app, pid: pid, layer: info[kCGWindowLayer as String] as? Int ?? -1,
                                     alpha: info[kCGWindowAlpha as String] as? Double ?? 1, size: bounds.size,
                                     ownPID: ProcessInfo.processInfo.processIdentifier, ownNames: ownNames) else { return nil }
        let title = (info[kCGWindowName as String] as? String).flatMap { $0.isEmpty ? nil : $0 }
        return Entry(id: id, app: app, pid: pid, bounds: bounds, title: title)
    }

    private static func bounds(of info: [String: Any]) -> CGRect? {
        guard let value = info[kCGWindowBounds as String], CFGetTypeID(value as CFTypeRef) == CFDictionaryGetTypeID() else { return nil }
        return CGRect(dictionaryRepresentation: value as! CFDictionary)
    }
}

extension CGRect {
    /// From the window server's coordinates (y down from the top of the main screen) to AppKit's (y up).
    @MainActor var flippedToAppKit: CGRect {
        // The main screen in this sense is always the first: the one with the menu bar at the origin.
        let height = NSScreen.screens.first?.frame.height ?? 0
        return CGRect(x: minX, y: height - maxY, width: width, height: self.height)
    }
}
