import CoreGraphics
import Foundation

/// Where the snail sits: on the top edge of the watched window, or tucked in a corner when he can't.
/// All rectangles are in AppKit screen coordinates (origin bottom-left, y up).
public enum PerchPlacement {
    public struct Screen: Equatable, Sendable {
        public var frame: CGRect
        /// The frame less the menu bar and Dock.
        public var visibleFrame: CGRect

        public init(frame: CGRect, visibleFrame: CGRect) {
            self.frame = frame; self.visibleFrame = visibleFrame
        }
    }

    public struct Spot: Equatable, Sendable {
        public var frame: CGRect
        /// True when he's inside the window's own top corner, over its content: only when there's
        /// nowhere outside the window for him.
        public var tucked: Bool
        /// True when he's beside the window, level with its top, because there's no room above it.
        public var beside: Bool = false
    }

    /// How far in from the window's right-hand corner he sits.
    public static let inset: CGFloat = 18
    /// The gap kept from the screen's edges when tucked.
    public static let margin: CGFloat = 8

    /// Nil when the window isn't on any screen.
    public static func spot(window: CGRect, perch: CGSize, screens: [Screen]) -> Spot? {
        // The screen holding most of the window.
        let home = screens
            .map { (screen: $0, shared: area($0.frame.intersection(window))) }
            .filter { $0.shared > 0 }
            .max { $0.shared < $1.shared }?.screen
        guard let home else { return nil }

        let fullScreen = abs(window.minX - home.frame.minX) < 1 && abs(window.maxX - home.frame.maxX) < 1
            && abs(window.minY - home.frame.minY) < 1 && abs(window.maxY - home.frame.maxY) < 1
        if fullScreen {
            // No menu bar in full screen, so the corner of the whole screen.
            return Spot(frame: corner(of: window, within: home.frame, perch: perch), tucked: true)
        }

        // On the top edge, near the right-hand corner.
        var x = window.maxX - inset - perch.width
        // A narrow window: stay on it. A window hanging off the side: stay on the screen.
        x = max(x, window.minX)
        x = min(max(x, home.visibleFrame.minX + margin), home.visibleFrame.maxX - margin - perch.width)
        let onEdge = CGRect(x: x, y: window.maxY, width: perch.width, height: perch.height)
        // There has to be room above the window: not under the menu bar, not off the top of the screen.
        // The room can be on another display (one arranged above this one).
        if screens.contains(where: { contains($0.visibleFrame, onEdge) }) {
            return Spot(frame: onEdge, tucked: false)
        }
        // No room above (a window against the menu bar): beside its top corner, right or else left, so he
        // doesn't sit over the window's own title bar and buttons.
        let top = min(window.maxY, home.visibleFrame.maxY) - perch.height
        let right = CGRect(x: window.maxX + margin, y: top, width: perch.width, height: perch.height)
        let left = CGRect(x: window.minX - margin - perch.width, y: top, width: perch.width, height: perch.height)
        for side in [right, left] where top >= window.minY && contains(home.visibleFrame, side) {
            return Spot(frame: side, tucked: false, beside: true)
        }
        // Nowhere outside it (a window filling the screen): tuck him inside the window's own top corner,
        // never off in some other part of the screen.
        return Spot(frame: corner(of: window, within: home.visibleFrame, perch: perch), tucked: true)
    }

    /// True when a window in front of the watched one overlaps where he'd sit, so he'd be drawn over
    /// someone else's window. `inFront` are those windows' frames, in the same coordinates as `spot`.
    public static func isCovered(_ spot: CGRect, by inFront: [CGRect]) -> Bool {
        // A sliver of overlap (a shadowless edge touching) doesn't count.
        inFront.contains { area($0.intersection(spot)) > 4 }
    }

    /// Top-right inside corner of the part of `window` that's within `area`.
    private static func corner(of window: CGRect, within area: CGRect, perch: CGSize) -> CGRect {
        let shown = window.intersection(area).isNull ? area : window.intersection(area)
        var x = shown.maxX - margin - perch.width
        x = min(max(x, area.minX + margin), area.maxX - margin - perch.width)
        var y = shown.maxY - margin - perch.height
        y = min(max(y, area.minY + margin), area.maxY - margin - perch.height)
        return CGRect(x: x, y: y, width: perch.width, height: perch.height)
    }

    private static func contains(_ outer: CGRect, _ inner: CGRect) -> Bool {
        // Half a point of slack for frames that don't land on whole points.
        outer.insetBy(dx: -0.5, dy: -0.5).contains(inner)
    }

    private static func area(_ rect: CGRect) -> CGFloat {
        rect.isNull ? 0 : rect.width * rect.height
    }
}
