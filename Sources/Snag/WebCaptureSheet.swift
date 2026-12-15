import SwiftUI
import SnagCore

/// Asks for a web address, takes the screenshots, and hands the files back to be inspected.
/// Knows nothing about the rest of the app: files go out through `onCaptured`, which says what (if
/// anything) the screen limit held back.
struct WebCaptureSheet: View {
    /// The files and the site they're from ("steve.mn").
    var onCaptured: ([URL], String, [String: WebOrigin]) -> String?
    /// Told when a capture starts and ends, so an update waits for it.
    var started: () -> Void = {}
    var ended: () -> Void = {}
    var dismiss: () -> Void

    @State private var address: String
    @State private var sizes = Set(WebSize.allCases)
    @State private var appearance = WebAppearance.dark
    @State private var wholePage = true
    @State private var everyPage = false
    @State private var progress: String?
    @State private var problem: String?
    /// Set once the screenshots are handed over but there is something to tell the owner first.
    @State private var notes: [String]?
    @State private var job: Task<Void, Never>?
    /// Which capture is the live one. A stopped capture can still be winding down when the next
    /// starts; it must not touch the sheet once it has been replaced.
    @State private var jobID = UUID()
    /// Said in plain ink after Stop: not a problem, just what happened.
    @State private var stopped = false
    @Environment(\.drawingToImage) private var drawingToImage

    /// `address`, `progress`, `problem` and the options are only for drawing the sheet to an image in a chosen state.
    init(address: String = "", progress: String? = nil, problem: String? = nil,
         appearance: WebAppearance = .dark, wholePage: Bool = true, everyPage: Bool = false,
         onCaptured: @escaping ([URL], String, [String: WebOrigin]) -> String?,
         started: @escaping () -> Void = {}, ended: @escaping () -> Void = {}, dismiss: @escaping () -> Void) {
        self.started = started
        self.ended = ended
        _appearance = State(initialValue: appearance)
        _wholePage = State(initialValue: wholePage)
        _everyPage = State(initialValue: everyPage)
        self.onCaptured = onCaptured
        self.dismiss = dismiss
        _address = State(initialValue: address)
        _progress = State(initialValue: progress)
        _problem = State(initialValue: problem)
    }

    private var capturing: Bool { progress != nil }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            Divider().overlay(Theme.rule)
            if let notes {
                finished(notes)
            } else {
                form
            }
            Divider().overlay(Theme.rule)
            footer
        }
        .frame(width: 460)
        .background(Theme.paper)
        // The paper is light whatever the window is, so the text field's cursor and selection must be too.
        .environment(\.colorScheme, .light)
        .onDisappear { job?.cancel() }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text("Inspect a web page")
                .font(Theme.body(15, weight: .semibold))
                .foregroundStyle(Theme.ink)
        }
        .padding(.horizontal, 16)
        .padding(.top, 18)
        .padding(.bottom, 12)
    }

    private var form: some View {
        VStack(alignment: .leading, spacing: 16) {
            field("Address") {
                addressField
                    .font(Theme.body(13))
                    .foregroundStyle(Theme.ink)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Theme.ink.opacity(0.05), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(Theme.ink.opacity(0.18), lineWidth: 1))
            }
            // Side by side when they fit; the ticks can make the sizes too wide for that.
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .top, spacing: 20) { sizeField; appearanceField }
                VStack(alignment: .leading, spacing: 16) { sizeField; appearanceField }
            }
            VStack(alignment: .leading, spacing: 10) {
                Toggle(isOn: $wholePage) {
                    tickLabel("Whole page", "Scrolls down and takes up to \(WebShot.maxSlices) screenshots of each size. Off, it takes only the top.")
                }
                Toggle(isOn: $everyPage) {
                    tickLabel("Every page in the sitemap", "Captures up to \(Sitemap.defaultLimit) pages the site lists, not only this one.")
                }
            }
            .toggleStyle(PaperTickStyle())
            status
        }
        .padding(16)
        .disabled(capturing)
    }

    private var sizeField: some View {
        // Pick any: each one ticked.
        field("Sizes") {
            HStack(spacing: 6) {
                ForEach(WebSize.allCases, id: \.self) { size in
                    choice(size.title, on: sizes.contains(size), help: "\(size.width) by \(size.height) points") {
                        if sizes.contains(size) { sizes.remove(size) } else { sizes.insert(size) }
                    }
                }
            }
        }
    }

    private var appearanceField: some View {
        // Pick one: one track, the chosen part filled.
        field("Appearance") {
            HStack(spacing: 0) {
                ForEach(WebAppearance.allCases, id: \.self) { look in
                    Button(look.title) { appearance = look }
                        .buttonStyle(SegmentStyle(on: appearance == look))
                        .help(look == .both ? "Every screenshot twice, light then dark" : "Ask the site for its \(look.rawValue) look")
                        .accessibilityAddTraits(appearance == look ? .isSelected : [])
                }
            }
            .padding(2)
            .background(Theme.ink.opacity(0.07), in: Capsule())
        }
    }

    /// A real text field in the app; plain text when drawing to an image, where fields come out empty.
    @ViewBuilder private var addressField: some View {
        if drawingToImage {
            Text(address.isEmpty ? Self.placeholder : address)
                .foregroundStyle(address.isEmpty ? Theme.inkDim : Theme.ink)
        } else {
            TextField(Self.placeholder, text: $address)
                .textFieldStyle(.plain)
                .onSubmit(capture)
                .onChange(of: address) { _, _ in problem = nil; stopped = false }
                .accessibilityLabel("Web address")
        }
    }

    static let placeholder = "example.com or localhost:3000"

    @ViewBuilder private var status: some View {
        if let problem {
            Text(problem)
                .font(Theme.body(12, weight: .medium))
                .foregroundStyle(Theme.majorText)
                .fixedSize(horizontal: false, vertical: true)
        } else if stopped {
            Text("Stopped. Nothing was handed to the inspector. Change anything you like and press Inspect again.")
                .font(Theme.body(12))
                .foregroundStyle(Theme.inkDim)
                .fixedSize(horizontal: false, vertical: true)
        } else if let progress {
            CaptureTrack(text: progress)
        } else if let cost {
            VStack(alignment: .leading, spacing: 2) {
                Text(summary)
                    .foregroundStyle(Theme.inkDim)
                Text(cost)
                    .fontWeight(.semibold)
                    .foregroundStyle(Theme.ink)
            }
            .font(Theme.body(12))
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityElement(children: .combine)
        } else {
            Text(summary)
                .font(Theme.body(12))
                .foregroundStyle(Theme.inkDim)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    /// What pressing Inspect will do, in numbers: the most screenshots these options can make, and
    /// how many of them he inspects in one go.
    private var most: Int {
        let pages = everyPage ? Sitemap.defaultLimit : 1
        let slices = wholePage ? WebShot.maxSlices : 1
        return pages * sizes.count * appearance.each.count * slices
    }

    private var summary: String {
        guard !sizes.isEmpty else { return "Choose at least one size." }
        let limit = Preferences.screenLimit
        let exact = !wholePage && !everyPage
        var text = exact ? "\(most) \(most == 1 ? "screenshot" : "screenshots")." : "Up to \(most) screenshots."
        if most > limit { text += " He inspects the first \(limit)." }
        return text
    }

    /// What inspecting them costs on the owner's Claude Code account, at most.
    private var cost: String? {
        guard !sizes.isEmpty else { return nil }
        let estimate = WebShot.costEstimate(screens: min(most, Preferences.screenLimit))
        let said = estimate.prefix(1).uppercased() + estimate.dropFirst()
        let exact = !wholePage && !everyPage
        return exact ? "\(said) on your Claude Code account." : "\(said) at most; short pages cost less."
    }

    private func finished(_ notes: [String]) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("The screenshots are with the inspector. A few things to know:")
                .font(Theme.body(13, weight: .semibold))
                .foregroundStyle(Theme.ink)
            Scroller {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(Array(notes.enumerated()), id: \.offset) { _, note in
                        Text(note)
                            .font(Theme.body(12))
                            .foregroundStyle(Theme.inkDim)
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }
            .frame(maxHeight: 180)
        }
        .padding(16)
    }

    private var footer: some View {
        HStack(spacing: 8) {
            if notes == nil {
                Button("Sign in first…") { WebSignInWindow.show(startingAt: WebShot.address(from: address)) }
                    .buttonStyle(PaperButtonStyle(prominent: false))
                    .disabled(capturing)
                    .help("Open the site in a window and sign in. You stay signed in for captures after that.")
            }
            Spacer()
            if notes != nil {
                Button("Close") { dismiss() }
                    .buttonStyle(PaperButtonStyle(prominent: true))
                    .keyboardShortcut(.defaultAction)
            } else {
                Button(capturing ? "Stop" : "Cancel") {
                    if capturing { stop() } else { dismiss() }
                }
                .buttonStyle(PaperButtonStyle(prominent: false))
                .keyboardShortcut(.cancelAction)
                .help(capturing ? "Stop capturing. The sheet stays open so you can try again." : "Close without capturing")
                Button("Inspect", action: capture)
                    .buttonStyle(PaperButtonStyle(prominent: true))
                    .disabled(capturing || sizes.isEmpty || address.trimmingCharacters(in: .whitespaces).isEmpty)
                    .help("Take the screenshots and hand them to the inspector")
            }
        }
        .padding(12)
    }

    // MARK: Pieces

    private func field<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(Theme.body(11, weight: .medium))
                .foregroundStyle(Theme.inkDim)
            content()
        }
    }

    private func choice(_ title: String, on: Bool, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 4) {
                if on { Image(systemName: "checkmark").font(Theme.plain(9, weight: .heavy)) }
                Text(title)
            }
        }
            .buttonStyle(PaperButtonStyle(prominent: on))
            .lineLimit(1)
            .fixedSize()
            .accessibilityLabel(title)
            .help(help)
            .accessibilityAddTraits(on ? .isSelected : [])
    }

    private func tickLabel(_ title: String, _ detail: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(Theme.body(13, weight: .semibold))
                .foregroundStyle(Theme.ink)
            Text(detail)
                .font(Theme.body(12))
                .foregroundStyle(Theme.inkDim)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    // MARK: Capturing

    private func capture() {
        guard !capturing, !sizes.isEmpty else { return }
        guard let url = WebShot.address(from: address) else {
            problem = WebShot.addressProblem(address) ?? "That isn't a web address. Try example.com or localhost:3000."
            return
        }
        problem = nil
        stopped = false
        progress = "Opening \(WebShot.site(url))"
        var request = WebCapture.Request(url: url)
        request.sizes = WebSize.allCases.filter(sizes.contains)
        request.appearance = appearance
        request.wholePage = wholePage
        request.everyPage = everyPage
        // No more pages than he'd inspect from files in one go.
        request.limit = Preferences.screenLimit
        let id = UUID()
        jobID = id
        started()
        job = Task {
            defer { ended() }
            do {
                let outcome = try await WebCapture().run(request, progress: { if jobID == id { progress = $0 } })
                guard !Task.isCancelled, jobID == id else { return }
                let heldBack = onCaptured(outcome.files, WebShot.site(url), outcome.origins)
                let said = (heldBack.map { [$0] } ?? []) + outcome.notes
                // Nothing to report: straight back to the walk-round.
                if said.isEmpty { dismiss() } else { notes = said }
            } catch is CancellationError {
            } catch {
                if jobID == id, !Task.isCancelled { problem = error.localizedDescription }
            }
            guard jobID == id else { return }
            progress = nil
            job = nil
        }
    }

    /// Stops the capture at once and puts the sheet back as it was, ready to go again. The capture
    /// winds down by itself (within a second or so) and no longer touches the sheet.
    private func stop() {
        job?.cancel()
        job = nil
        jobID = UUID()
        progress = nil
        problem = nil
        stopped = true
    }
}

/// One part of a pick-one track: filled in ink when chosen.
struct SegmentStyle: ButtonStyle {
    var on: Bool
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(Theme.body(12, weight: .semibold))
            .foregroundStyle(on ? Theme.paper : Theme.ink)
            .lineLimit(1)
            .fixedSize()
            .padding(.horizontal, 12)
            .padding(.vertical, 5)
            .background(on ? Theme.ink : .clear, in: Capsule())
            .opacity(enabled ? (configuration.isPressed ? 0.8 : 1) : 0.38)
            .contentShape(Capsule())
    }
}

/// A tick box drawn in ink, so it sits on the paper like the rest of the sheet.
struct PaperTickStyle: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        Button { configuration.isOn.toggle() } label: {
            HStack(alignment: .top, spacing: 10) {
                RoundedRectangle(cornerRadius: 4, style: .continuous)
                    .fill(configuration.isOn ? Theme.ink : Theme.ink.opacity(0.05))
                    .overlay(RoundedRectangle(cornerRadius: 4, style: .continuous).strokeBorder(Theme.ink.opacity(configuration.isOn ? 0 : 0.35), lineWidth: 1))
                    .overlay {
                        if configuration.isOn {
                            Image(systemName: "checkmark").font(Theme.plain(9, weight: .heavy)).foregroundStyle(Theme.paper)
                        }
                    }
                    .frame(width: 16, height: 16)
                    .padding(.top, 1)
                configuration.label
                Spacer(minLength: 0)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(configuration.isOn ? .isSelected : [])
    }
}


/// The capture in progress: he crawls along a line, left to right, leaving a trail, past a marker for
/// each screenshot run. Where he is on the line is how far through the capture is.
private struct CaptureTrack: View {
    var text: String
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.drawingToImage) private var drawingToImage

    private let pixel: CGFloat = 2
    private var snailWidth: CGFloat { CGFloat(SnailView.columns) * pixel }
    private var snailHeight: CGFloat { CGFloat(SnailView.rows) * pixel }

    /// "Capturing example.com, home, desktop (3 of 3)" → what, 3, 3. Nil before the first capture.
    private var step: (what: String, at: Int, of: Int)? {
        guard text.hasSuffix(")"), let open = text.lastIndex(of: "(") else { return nil }
        let numbers = text[text.index(after: open)...].dropLast().components(separatedBy: " of ").compactMap { Int($0) }
        guard numbers.count == 2, numbers[1] > 0 else { return nil }
        return (text[..<open].trimmingCharacters(in: .whitespaces), min(numbers[0], numbers[1]), numbers[1])
    }

    /// Part-way through the run he's on, so the last one doesn't look finished before it is.
    private var fraction: CGFloat {
        guard let step else { return 0 }
        return (CGFloat(step.at) - 0.5) / CGFloat(step.of)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            GeometryReader { geometry in
                let run = max(geometry.size.width - snailWidth, 0)
                let x = run * fraction
                ZStack(alignment: .bottomLeading) {
                    Rectangle().fill(Theme.ink.opacity(0.14)).frame(height: 2)
                    Rectangle().fill(Theme.tape).frame(width: x + snailWidth * 0.5, height: 2)
                    // One marker where each run ends; few enough to tell apart, or none.
                    if let step, step.of <= 12 {
                        ForEach(1...step.of, id: \.self) { index in
                            let done = index < step.at
                            RoundedRectangle(cornerRadius: 1.5)
                                .fill(done ? Theme.fixed : Theme.paper)
                                .overlay(RoundedRectangle(cornerRadius: 1.5).strokeBorder(done ? Theme.fixed : Theme.ink.opacity(0.35), lineWidth: 1.5))
                                .frame(width: 8, height: 8)
                                .offset(x: snailWidth + run * CGFloat(index) / CGFloat(step.of) - 8, y: 3)
                        }
                    }
                    crawler.offset(x: x, y: -2)
                }
                .frame(maxHeight: .infinity, alignment: .bottom)
                .animation(reduceMotion ? nil : .spring(response: 0.7, dampingFraction: 0.82), value: fraction)
            }
            .frame(height: snailHeight + 8)
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(step?.what ?? text)
                    .font(Theme.body(12, weight: .medium))
                    .foregroundStyle(Theme.ink)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 0)
                if let step {
                    Text("\(step.at) of \(step.of)")
                        .font(Theme.body(11, weight: .medium))
                        .foregroundStyle(Theme.inkDim)
                }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(text)
    }

    /// He inches along as he goes. Still when Reduce Motion is on.
    private var crawler: some View { SnailView(pixel: pixel, mood: .walking) }
}
