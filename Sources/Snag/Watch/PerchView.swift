import SwiftUI
import SnagCore

/// The snail on the watched window's top edge, with a small badge for what he's up to.
/// No speech here: he's on someone else's window, so he keeps quiet.
struct PerchView: View {
    var state: Watcher.State

    static let pixel: CGFloat = 3
    /// Room above his hat and in front of him for the badge.
    static let size = CGSize(width: CGFloat(SnailView.columns) * pixel + 26, height: CGFloat(SnailView.rows) * pixel + 10)

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.drawingToImage) private var drawingToImage

    var body: some View {
        // He sits at the right-hand end of the window, so he faces left: looking at the screen he's
        // inspecting, not off the edge of it.
        ZStack(alignment: .bottomTrailing) {
            SnailView(pixel: Self.pixel, mood: mood)
                .scaleEffect(x: -1, y: 1)
                .saturation(isPaused ? 0.2 : 1)
                .opacity(isPaused ? 0.6 : 1)
                // A dark rim, so the white hat doesn't vanish against a white window behind him.
                .shadow(color: .black.opacity(0.55), radius: 0.6)
                .shadow(color: .black.opacity(0.3), radius: 2, y: 1)
                .padding(.trailing, 4)
            badge
                .frame(width: 24, height: 24)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .transition(.opacity)
        }
        // Pinned to the bottom, so his foot is on the edge whether or not there is a badge.
        .frame(width: Self.size.width, height: Self.size.height, alignment: .bottomTrailing)
        .animation(.easeOut(duration: 0.3), value: state)
    }

    /// He acts out what the badge says.
    private var mood: SnailMood {
        switch state {
        case .watching: .idle
        case .looking: .looking
        case .found: .found
        case .clean: .pleased
        case .paused: .dozing
        }
    }

    private var isPaused: Bool {
        if case .paused = state { return true }
        return false
    }

    @ViewBuilder private var badge: some View {
        switch state {
        case .watching:
            EmptyView()
        case .looking:
            LookingDots(moving: !reduceMotion && !drawingToImage)
        case .found(let count, let major):
            // The sticker has room for two digits.
            Sticker(number: min(count, 99), colour: major ? Theme.major : Theme.minor, size: 22)
        case .clean:
            Sticker(number: 0, colour: Theme.fixed, size: 20, ticked: true)
        case .paused:
            PauseMark()
        }
    }
}

/// Three dots on a dark tab: he's having a look. They step up in turn, or sit still under Reduce Motion.
private struct LookingDots: View {
    var moving: Bool

    var body: some View {
        if moving {
            TimelineView(.periodic(from: .now, by: 0.32)) { timeline in
                dots(raised: Int(timeline.date.timeIntervalSinceReferenceDate / 0.32) % 4)
            }
        } else {
            dots(raised: nil)
        }
    }

    private func dots(raised: Int?) -> some View {
        HStack(spacing: 3) {
            ForEach(0..<3, id: \.self) { index in
                Rectangle()
                    .fill(Theme.paper)
                    .frame(width: 3, height: 3)
                    .offset(y: index == raised ? -3 : 0)
            }
        }
        .frame(width: 24, height: 15)
        .background(Theme.ink, in: RoundedRectangle(cornerRadius: 4, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 4, style: .continuous).strokeBorder(Color.white.opacity(0.9), lineWidth: 1.5))
        .shadow(color: .black.opacity(0.35), radius: 2, y: 1)
    }
}

/// Two bars on a dark disc.
private struct PauseMark: View {
    var body: some View {
        HStack(spacing: 3) {
            Rectangle().fill(Theme.paper).frame(width: 3, height: 8)
            Rectangle().fill(Theme.paper).frame(width: 3, height: 8)
        }
        .frame(width: 20, height: 20)
        .background(Theme.ink, in: Circle())
        .overlay(Circle().strokeBorder(Color.white.opacity(0.9), lineWidth: 1.5))
        .shadow(color: .black.opacity(0.35), radius: 2, y: 1)
    }
}

/// The perch wired to a Watcher.
struct LivePerchView: View {
    @ObservedObject var watcher: Watcher

    var body: some View {
        PerchView(state: watcher.state)
    }
}

extension Watcher.State {
    /// One plain line for the tooltip and VoiceOver.
    func summary(app: String, automatic: Bool = false) -> String {
        // Automatic: a click opens Snag. Otherwise a click inspects the screen that's up.
        let more = automatic ? "Click to open Snag." : "Click to inspect this screen. Right-click to open Snag."
        switch self {
        case .watching: return automatic ? "Watching \(app). \(more)" : "On \(app). \(more)"
        case .looking: return "Inspecting a screen of \(app)."
        case .found(let count, let major):
            let snags = count == 1 ? "1 open snag" : "\(count) open snags"
            return major ? "\(snags), at least one major. \(more)" : "\(snags). \(more)"
        case .clean: return "Nothing to send back on that screen. \(more)"
        case .paused(let reason): return reason
        }
    }
}
