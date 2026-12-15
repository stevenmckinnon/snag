import AppKit
import SwiftUI
import SnagCore

/// Pick the window he should follow. On paper, like the snag list.
struct WindowPickerSheet: View {
    var onPick: (WindowList.Entry) -> Void
    var dismiss: () -> Void

    @State private var entries: [WindowList.Entry]
    @State private var selected: WindowList.Entry.ID?
    @State private var allowed: Bool
    @AppStorage("watchAutomatically") private var watchAutomatically = false

    /// `entries` and `allowed` are only given when drawing the sheet to an image.
    init(entries: [WindowList.Entry]? = nil, allowed: Bool? = nil,
         onPick: @escaping (WindowList.Entry) -> Void, dismiss: @escaping () -> Void) {
        self.onPick = onPick
        self.dismiss = dismiss
        let entries = entries ?? WindowList.current()
        _entries = State(initialValue: entries)
        _selected = State(initialValue: entries.first?.id)
        _allowed = State(initialValue: allowed ?? WindowCapture.hasPermission)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            Divider().overlay(Theme.rule)
            list
            Divider().overlay(Theme.rule)
            footer
        }
        .frame(width: 460, height: 470)
        .background(Theme.paper)
        // Back from System Settings, or from opening the app to be watched: list what's there now.
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in refresh() }
    }

    private var header: some View {
        HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Which window should he watch?")
                    .font(Theme.body(15, weight: .semibold))
                    .foregroundStyle(Theme.ink)
                Text(watchAutomatically
                     ? "Use the window as normal. Each new screen it settles on is inspected, up to \(Preferences.screenLimit) at a time."
                     : "He sits on top of the window. Click him when a screen is ready and he inspects it.")
                    .font(Theme.body(12))
                    .foregroundStyle(Theme.inkDim)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 12)
            Button(action: refresh) {
                Label("Refresh", systemImage: "arrow.clockwise")
            }
            .buttonStyle(PaperButtonStyle(prominent: false, small: true))
            .help("List the windows that are open now")
        }
        .padding(.horizontal, 16)
        .padding(.top, 18)
        .padding(.bottom, 12)
    }

    @ViewBuilder private var list: some View {
        if entries.isEmpty {
            VStack(spacing: 6) {
                Text("No windows to watch")
                    .font(Theme.body(14, weight: .semibold))
                    .foregroundStyle(Theme.ink)
                Text("Open the app or simulator you want inspected, then refresh.")
                    .font(Theme.body(12))
                    .foregroundStyle(Theme.inkDim)
                    .multilineTextAlignment(.center)
            }
            .padding(24)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            Scroller {
                VStack(spacing: 0) {
                    ForEach(entries) { entry in
                        // A button, so a row can be chosen with VoiceOver and the keyboard, not only clicked.
                        Button { selected = entry.id } label: {
                            WindowRow(entry: entry, selected: entry.id == selected)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .simultaneousGesture(TapGesture(count: 2).onEnded { onPick(entry) })
                        Divider().overlay(Theme.rule)
                    }
                }
            }
            .frame(maxHeight: .infinity)
        }
    }

    private var footer: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(allowed
                     ? "He only takes pictures of this window. Each screen he inspects is one Claude Code call, \(WebShot.costEstimate(screens: 1))."
                     : "Snag doesn't have Screen Recording permission yet. macOS asks the first time you watch a window. If you turned it down, turn it on in System Settings, then reopen Snag.")
                    .font(Theme.body(11))
                    .foregroundStyle(Theme.inkDim)
                    .fixedSize(horizontal: false, vertical: true)
                if !allowed {
                    Spacer(minLength: 0)
                    Button("Open Settings") { WindowCapture.openSettings() }
                        .buttonStyle(PaperButtonStyle(prominent: false, small: true))
                        .help("Open Screen & System Audio Recording in System Settings")
                }
            }
            HStack(spacing: 8) {
                Spacer()
                Button("Cancel", action: dismiss)
                    .buttonStyle(PaperButtonStyle(prominent: false))
                    .keyboardShortcut(.cancelAction)
                Button("Watch this window") {
                    if let entry = entries.first(where: { $0.id == selected }) { onPick(entry) }
                }
                .buttonStyle(PaperButtonStyle(prominent: true))
                .keyboardShortcut(.defaultAction)
                .disabled(!entries.contains { $0.id == selected })
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }

    private func refresh() {
        entries = WindowList.current()
        allowed = WindowCapture.hasPermission
        if !entries.contains(where: { $0.id == selected }) { selected = entries.first?.id }
    }
}

private struct WindowRow: View {
    var entry: WindowList.Entry
    var selected: Bool

    var body: some View {
        HStack(spacing: 10) {
            if let icon = NSRunningApplication(processIdentifier: entry.pid)?.icon {
                Image(nsImage: icon)
                    .resizable()
                    .frame(width: 24, height: 24)
                    .accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(entry.app)
                    .font(Theme.body(13, weight: .semibold))
                    .foregroundStyle(Theme.ink)
                    .lineLimit(1)
                // Titles are only readable once Screen Recording is allowed.
                if let title = entry.title {
                    Text(title)
                        .font(Theme.body(12))
                        .foregroundStyle(Theme.inkDim)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }
            Spacer(minLength: 8)
            // Verbatim, so 1280 isn't written "1,280".
            Text(verbatim: "\(Int(entry.bounds.width)) × \(Int(entry.bounds.height))")
                .font(Theme.label(10))
                .foregroundStyle(Theme.inkDim)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 9)
        .background(selected ? Theme.tape.opacity(0.18) : .clear)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
    }
}
