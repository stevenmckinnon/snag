import SwiftUI
import SnagCore

/// Asks for a web address, takes the screenshots, and hands the files back to be inspected.
/// Knows nothing about the rest of the app: files go out through `onCaptured`, which says what (if
/// anything) the screen limit held back.
struct WebCaptureSheet: View {
    /// The files and the site they're from ("steve.mn").
    var onCaptured: ([URL], String, [String: WebOrigin]) -> String?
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
         onCaptured: @escaping ([URL], String, [String: WebOrigin]) -> String?, dismiss: @escaping () -> Void) {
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
            Text("WEB PAGE")
                .font(Theme.label(11, weight: .bold))
                .kerning(1.6)
                .foregroundStyle(Theme.inkDim)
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
            field("ADDRESS") {
                addressField
                    .font(Theme.body(13))
                    .foregroundStyle(Theme.ink)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Theme.ink.opacity(0.05), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(Theme.ink.opacity(0.18), lineWidth: 1))
            }
            HStack(alignment: .top, spacing: 24) {
                field("SIZES") {
                    HStack(spacing: 6) {
                        ForEach(WebSize.allCases, id: \.self) { size in
                            choice(size.title, on: sizes.contains(size), help: "\(size.width) by \(size.height) points") {
                                if sizes.contains(size) { sizes.remove(size) } else { sizes.insert(size) }
                            }
                        }
                    }
                }
                field("APPEARANCE") {
                    HStack(spacing: 6) {
                        ForEach(WebAppearance.allCases, id: \.self) { look in
                            choice(look.title, on: appearance == look, help: look == .both ? "Every screenshot twice, light then dark" : "Ask the site for its \(look.rawValue) look") {
                                appearance = look
                            }
                        }
                    }
                }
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

    /// A real text field in the app; plain text when drawing to an image, where fields come out empty.
    @ViewBuilder private var addressField: some View {
        if drawingToImage {
            Text(address.isEmpty ? "usedashbar.com" : address)
        } else {
            TextField("usedashbar.com", text: $address)
                .textFieldStyle(.plain)
                .onSubmit(capture)
                .onChange(of: address) { _, _ in problem = nil; stopped = false }
                .accessibilityLabel("Web address")
        }
    }

    @ViewBuilder private var status: some View {
        if let problem {
            Text(problem)
                .font(Theme.body(12, weight: .medium))
                .foregroundStyle(Theme.major)
                .fixedSize(horizontal: false, vertical: true)
        } else if stopped {
            Text("Stopped. Nothing was handed to the inspector. Change anything you like and press Inspect again.")
                .font(Theme.body(12))
                .foregroundStyle(Theme.inkDim)
                .fixedSize(horizontal: false, vertical: true)
        } else if let progress {
            CaptureTrack(text: progress)
        } else {
            Text(summary)
                .font(Theme.label(11))
                .foregroundStyle(Theme.inkDim)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    /// What pressing Inspect will do, in numbers: the most screenshots these options can make, and
    /// how many of them he inspects in one go.
    private var summary: String {
        guard !sizes.isEmpty else { return "Choose at least one size." }
        let pages = everyPage ? Sitemap.defaultLimit : 1
        let slices = wholePage ? WebShot.maxSlices : 1
        let most = pages * sizes.count * appearance.each.count * slices
        var parts = [everyPage ? "up to \(pages) pages" : "this page",
                     "\(sizes.count) \(sizes.count == 1 ? "size" : "sizes")"]
        if appearance == .both { parts.append("light and dark") }
        if wholePage { parts.append("up to \(slices) screens down each page") }
        let what = parts.joined(separator: ", ")
        var text = (most == 1 && !wholePage && !everyPage) ? "1 screenshot: \(what)." : "At most \(most) screenshots: \(what)."
        let limit = Preferences.screenLimit
        if most > limit { text += " He inspects the first \(limit) (the limit for one go, in Settings)." }
        text += " Inspecting them costs \(WebShot.costEstimate(screens: min(most, limit))) at most on your Claude Code account; short pages cost less."
        return text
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
                .font(Theme.label(9, weight: .semibold))
                .kerning(1.0)
                .foregroundStyle(Theme.inkDim)
            content()
        }
    }

    private func choice(_ title: String, on: Bool, help: String, action: @escaping () -> Void) -> some View {
        Button(title, action: action)
            .buttonStyle(PaperButtonStyle(prominent: on))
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
            problem = WebShot.addressProblem(address) ?? "That isn't a web address. Try something like usedashbar.com."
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
        let id = UUID()
        jobID = id
        job = Task {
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
                            Image(systemName: "checkmark").font(.system(size: 9, weight: .heavy)).foregroundStyle(Theme.paper)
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

    /// "Capturing usedashbar.com, home, desktop (3 of 3)" → what, 3, 3. Nil before the first capture.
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
                    Text("\(step.at) OF \(step.of)")
                        .font(Theme.label(10, weight: .semibold))
                        .kerning(1)
                        .foregroundStyle(Theme.inkDim)
                }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(text)
    }

    /// He nods as he goes. Still when Reduce Motion is on.
    @ViewBuilder private var crawler: some View {
        if reduceMotion || drawingToImage {
            SnailView(pixel: pixel)
        } else {
            TimelineView(.periodic(from: .now, by: 0.4)) { context in
                let up = Int(context.date.timeIntervalSinceReferenceDate / 0.4) % 2 == 0
                SnailView(pixel: pixel).offset(y: up ? -2 : 0)
            }
        }
    }
}
