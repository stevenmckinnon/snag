import AppKit
import Combine
import SwiftUI
import SnagCore

/// A small floating panel that keeps the snail on the watched window's top edge.
/// It never takes the keyboard, and it stays out of the captures: each capture is of the watched
/// window alone (`SCContentFilter(desktopIndependentWindow:)`), so even when he's tucked inside the
/// window's corner he isn't in the picture. It floats, so it hides itself whenever another window is
/// in front of the watched one where he'd sit; otherwise he'd be left hovering over someone else's window.
@MainActor
final class PerchPanel: NSPanel {
    /// The owner clicked the snail.
    var onClick: (() -> Void)?
    /// "Open Snag" from the right-click menu.
    var onOpenSnag: (() -> Void)?
    /// "Stop watching" from the right-click menu. Stops the Watcher unless set.
    var onStopWatching: (() -> Void)?
    /// Where he'd sit each time that changes (nil when there's no window to sit on), and whether a
    /// window in front covers that spot so he's hidden. For the dev commands.
    var onPlaced: ((_ spot: PerchPlacement.Spot?, _ covered: Bool) -> Void)?

    private let watcher: Watcher
    private let clicks = ClickView()
    private var subscriptions: Set<AnyCancellable> = []

    init(watcher: Watcher) {
        self.watcher = watcher
        super.init(contentRect: CGRect(origin: .zero, size: PerchView.size),
                   styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        level = .floating
        isFloatingPanel = true
        hidesOnDeactivate = false
        isMovable = false
        isReleasedWhenClosed = false
        animationBehavior = .none
        // On whichever Space the watched window is on, over full-screen apps too, and not in the window cycle.
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle, .transient]

        // Size the click view first: the hosting view takes its bounds. Left at zero, SwiftUI centres
        // the snail on the panel's corner and only his head shows.
        clicks.frame = CGRect(origin: .zero, size: PerchView.size)
        let host = NSHostingView(rootView: LivePerchView(watcher: watcher))
        host.frame = clicks.bounds
        host.autoresizingMask = [.width, .height]
        clicks.addSubview(host)
        clicks.onClick = { [weak self] in self?.onClick?() }
        clicks.menuItems = { [weak self] in self?.menuItems() ?? [] }
        contentView = clicks

        // The watcher sends nil whenever the window is out of sight, closed, or no longer watched.
        watcher.sightings
            .sink { [weak self] sighting in self?.place(sighting) }
            .store(in: &subscriptions)
        // A display plugged in or out, or the Dock or menu bar moving, changes where he can sit.
        NotificationCenter.default.publisher(for: NSApplication.didChangeScreenParametersNotification)
            .sink { [weak self] _ in MainActor.assumeIsolated { self?.place(watcher.sightings.value) } }
            .store(in: &subscriptions)
        Publishers.CombineLatest(watcher.$window, watcher.$state)
            .sink { [weak self] window, state in
                let line = window.map { state.summary(app: $0.app, automatic: watcher.automatic) }
                self?.clicks.toolTip = line
                self?.clicks.setAccessibilityLabel(line)
            }
            .store(in: &subscriptions)
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    private var lastPlacement: (spot: PerchPlacement.Spot?, covered: Bool) = (nil, false)

    /// Nil hides him.
    private func place(_ sighting: Watcher.Sighting?) {
        let screens = NSScreen.screens.map { PerchPlacement.Screen(frame: $0.frame, visibleFrame: $0.visibleFrame) }
        var found: PerchPlacement.Spot?
        var covered = false
        if let sighting, watcher.isWatching {
            found = PerchPlacement.spot(window: sighting.frame, perch: PerchView.size, screens: screens)
            covered = found.map { PerchPlacement.isCovered($0.frame, by: sighting.inFront) } ?? false
        }
        if found != lastPlacement.spot || covered != lastPlacement.covered {
            lastPlacement = (found, covered)
            onPlaced?(found, covered)
        }
        guard let spot = found, !covered else {
            if isVisible { orderOut(nil) }
            return
        }
        if frame != spot.frame { setFrame(spot.frame, display: false) }
        if !isVisible { orderFrontRegardless() }
    }

    private func menuItems() -> [NSMenuItem] {
        var items: [NSMenuItem] = []
        items.append(ClosureItem(title: "Inspect this screen") { [weak self] in self?.watcher.snap() })
        items.append(ClosureItem(title: "Open Snag") { [weak self] in self?.onOpenSnag?() })
        items.append(.separator())
        if watcher.canCarryOn {
            items.append(ClosureItem(title: "Carry on watching") { [weak self] in self?.watcher.resume() })
        }
        items.append(ClosureItem(title: "Stop watching") { [weak self] in
            guard let self else { return }
            if let onStopWatching { onStopWatching() } else { watcher.stop() }
        })
        return items
    }
}

/// Takes the clicks for the whole perch, so SwiftUI never needs the panel to be key.
private final class ClickView: NSView {
    var onClick: (() -> Void)?
    var menuItems: (() -> [NSMenuItem])?

    override func hitTest(_ point: NSPoint) -> NSView? {
        frame.contains(point) ? self : nil
    }

    // The first click counts, even though Snag isn't the app in front.
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) {}

    // A pointing hand: he's something to press.
    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .pointingHand)
    }

    override func mouseUp(with event: NSEvent) {
        if bounds.contains(convert(event.locationInWindow, from: nil)) { onClick?() }
    }

    override func rightMouseDown(with event: NSEvent) {
        guard let items = menuItems?(), !items.isEmpty else { return }
        let menu = NSMenu()
        items.forEach(menu.addItem)
        NSMenu.popUpContextMenu(menu, with: event, for: self)
    }
}

/// A menu item that runs a closure.
private final class ClosureItem: NSMenuItem {
    private let run: () -> Void

    init(title: String, run: @escaping () -> Void) {
        self.run = run
        super.init(title: title, action: #selector(fire), keyEquivalent: "")
        target = self
    }

    @available(*, unavailable)
    required init(coder: NSCoder) { fatalError("not used") }

    @objc private func fire() { run() }
}
