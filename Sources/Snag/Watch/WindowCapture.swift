import AppKit
import CoreGraphics
import ImageIO
import ScreenCaptureKit
import UniformTypeIdentifiers

/// Takes a picture of one window, and only that window: nothing in front of it, nothing behind.
enum WindowCapture {
    enum Failure: Error, LocalizedError, Equatable {
        case noPermission
        case windowGone
        case failed(String)

        var errorDescription: String? {
            switch self {
            case .noPermission:
                return "Snag needs Screen Recording permission to watch a window. Turn it on in System Settings › Privacy & Security › Screen & System Audio Recording, then quit and reopen Snag. macOS doesn't let Snag record until it's reopened."
            case .windowGone:
                return "That window isn't on screen any more."
            case .failed(let why):
                return "Couldn't take a picture of the window. \(why)"
            }
        }
    }

    /// Whether macOS already lets Snag record the screen. Doesn't ask.
    static var hasPermission: Bool { CGPreflightScreenCaptureAccess() }

    /// Asks macOS for the permission. It shows its own prompt the first time only; after a no, the
    /// owner has to turn it on in System Settings, and usually restart Snag.
    @discardableResult
    static func askForPermission() -> Bool { CGRequestScreenCaptureAccess() }

    /// Opens the Screen Recording list in System Settings.
    @MainActor static func openSettings() {
        guard let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") else { return }
        NSWorkspace.shared.open(url)
    }

    /// The window at its own pixel size, without its shadow.
    /// `frame` is the window's frame in the window server's coordinates if the caller knows it, so a
    /// resize or a move to another display is noticed. `longestSide` shrinks the picture to at most
    /// that many pixels across, for when it's only going to be compared, not kept.
    static func capture(windowID: CGWindowID, frame: CGRect? = nil, longestSide: Int? = nil) async throws -> CGImage {
        guard hasPermission else { throw Failure.noPermission }
        let window = try await shareable(windowID, frame: frame)

        // A filter of one window leaves out everything else, the perch and Snag's own windows included.
        let filter = SCContentFilter(desktopIndependentWindow: window)
        var scale = CGFloat(filter.pointPixelScale)
        if let longestSide, longestSide > 0 {
            let longest = max(filter.contentRect.width, filter.contentRect.height)
            if longest > 0 { scale = min(scale, CGFloat(longestSide) / longest) }
        }
        let configuration = SCStreamConfiguration()
        configuration.width = max(1, Int((filter.contentRect.width * scale).rounded()))
        configuration.height = max(1, Int((filter.contentRect.height * scale).rounded()))
        configuration.ignoreShadowsSingleWindow = true
        configuration.showsCursor = false
        configuration.captureResolution = .best

        do {
            return try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: configuration)
        } catch {
            cache.forget(windowID)
            throw failure(from: error)
        }
    }

    /// Writes the picture as a PNG, making the folder if need be.
    static func writePNG(_ image: CGImage, to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        guard let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else {
            throw Failure.failed("Couldn't write \(url.lastPathComponent).")
        }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else { throw Failure.failed("Couldn't write \(url.lastPathComponent).") }
    }

    // MARK: Finding the window

    /// Listing every shareable window is slow, so the last answer is kept until the window changes
    /// size or moves to another display (where its pixel scale may differ).
    private static let cache = Cache()

    private static func shareable(_ id: CGWindowID, frame: CGRect?) async throws -> SCWindow {
        if let known = cache.window(id), frame == nil || stillMatches(known.frame, frame!) { return known }
        let content: SCShareableContent
        do {
            content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
        } catch {
            throw failure(from: error)
        }
        guard let window = content.windows.first(where: { $0.windowID == id }) else {
            cache.forget(id)
            throw Failure.windowGone
        }
        cache.remember(window)
        return window
    }

    private static func stillMatches(_ known: CGRect, _ now: CGRect) -> Bool {
        abs(known.width - now.width) < 1 && abs(known.height - now.height) < 1
            && display(at: known) == display(at: now)
    }

    /// The display under the middle of a frame (window server coordinates), or nil if none.
    private static func display(at frame: CGRect) -> CGDirectDisplayID? {
        var display: CGDirectDisplayID = 0
        var count: UInt32 = 0
        guard CGGetDisplaysWithPoint(CGPoint(x: frame.midX, y: frame.midY), 1, &display, &count) == .success, count > 0 else { return nil }
        return display
    }

    private static func failure(from error: Error) -> Failure {
        let error = error as NSError
        // -3801: the owner said no, or hasn't been asked.
        if error.domain == SCStreamErrorDomain, error.code == SCStreamError.Code.userDeclined.rawValue { return .noPermission }
        return .failed(error.localizedDescription)
    }

    private final class Cache: @unchecked Sendable {
        private let lock = NSLock()
        private var windows: [CGWindowID: SCWindow] = [:]

        func window(_ id: CGWindowID) -> SCWindow? { lock.withLock { windows[id] } }
        func remember(_ window: SCWindow) { lock.withLock { windows = [window.windowID: window] } }
        func forget(_ id: CGWindowID) { lock.withLock { windows[id] = nil } }
    }
}
