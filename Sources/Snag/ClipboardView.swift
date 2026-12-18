import SwiftUI
import SnagCore

/// The snag list for the selected screen, on his clipboard.
struct ClipboardView: View {
    @ObservedObject var model: AppModel
    /// The snag the owner is writing in, if any. The stage marks its place.
    @ObservedObject var draft: SnagDraft
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var contrast
    @AppStorage("handOverInTerminal") private var handOverInTerminal = false
    @Environment(\.renderPreview) private var preview
    /// The dismissed snags shown rather than folded away. Folded again on another screen.
    @State private var dismissedOpen: Bool?
    /// Measured, so the stamp is drawn whole in the empty part of the sheet or not at all.
    @State private var listHeight: CGFloat = 0
    @State private var contentBottom: CGFloat = .infinity
    @State private var stampSize: CGSize = .zero

    /// The stamp's gap below it, and the least room kept clear above it.
    private static let stampBottom: CGFloat = 36
    private static let stampClearance: CGFloat = 16

    /// The empty part of the sheet below the last row holds the whole stamp, turned as it is drawn.
    private var stampFits: Bool {
        guard stampSize != .zero, contentBottom.isFinite else { return false }
        // Typed as Double: an older compiler can't choose between the Double and CGFloat `sin` here.
        let angle: Double = SignedOffStamp.angle.radians
        let sine: Double = sin(angle), cosine: Double = cos(angle)
        let height = stampSize.width * CGFloat(abs(sine)) + stampSize.height * CGFloat(abs(cosine))
        return listHeight - contentBottom >= height + Self.stampBottom + Self.stampClearance
    }

    var body: some View {
        VStack(spacing: 0) {
            clip
            VStack(alignment: .leading, spacing: 0) {
                header
                Divider().overlay(Theme.rule)
                if let room = model.room, draft.isOpen(on: room.id) {
                    AddSnagForm(draft: draft, room: room.id, add: { addDraft(to: room.id) })
                    Divider().overlay(Theme.rule)
                }
                list
                    .coordinateSpace(name: ListSpace.name)
                    .background(GeometryReader { Color.clear.preference(key: ListHeightKey.self, value: $0.size.height) })
                    .onPreferenceChange(ListHeightKey.self) { listHeight = $0 }
                    .onPreferenceChange(ContentBottomKey.self) { contentBottom = $0 }
                    // The stamp sits in the empty part of the sheet below the last row, whole, or isn't
                    // drawn: the "Signed off on" line at the foot says it either way. It never covers a
                    // control or a word, and is never partly covered.
                    .background(alignment: .bottom) {
                        ZStack(alignment: .bottom) {
                            FormLines()
                            if model.signedOff {
                                SignedOffStamp()
                                    .background(GeometryReader { Color.clear.preference(key: StampSizeKey.self, value: $0.size) })
                                    .onPreferenceChange(StampSizeKey.self) { stampSize = $0 }
                                    .opacity(stampFits ? 1 : 0)
                                    .accessibilityHidden(!stampFits)
                                    .padding(.bottom, Self.stampBottom)
                                    .transition(reduceMotion ? .opacity : .scale(scale: 1.7).combined(with: .opacity))
                            }
                        }
                        .animation(reduceMotion ? .easeOut(duration: 0.15) : .spring(response: 0.28, dampingFraction: 0.62), value: model.signedOff)
                    }
                tally
                Divider().overlay(Theme.rule)
                footer
            }
            .background(Theme.paper)
            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
            .shadow(color: .black.opacity(0.35), radius: 12, y: 6)
        }
    }

    /// The metal clip at the top of the board: a slot pressed into it, light along its top edge.
    private var clip: some View {
        let shape = RoundedRectangle(cornerRadius: 4, style: .continuous)
        return shape
            .fill(LinearGradient(colors: [Theme.clipTop, Theme.clipBottom], startPoint: .top, endPoint: .bottom))
            .overlay(alignment: .top) {
                Rectangle().fill(Theme.clipHighlight).frame(height: 1).padding(.horizontal, 3).padding(.top, 1)
            }
            .overlay {
                Capsule().fill(Theme.clipSlot).frame(width: 28, height: 6).offset(y: -1)
            }
            .overlay(shape.strokeBorder(Theme.clipEdge, lineWidth: 1))
            .frame(width: 96, height: 18)
            .offset(y: 8)
            .zIndex(1)
            .accessibilityHidden(true)
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text("SNAG LIST")
                .font(Theme.label(11, weight: .bold))
                .kerning(1.6)
                .foregroundStyle(Theme.dimInk(contrast))
            Text(model.room.map { $0.screen ?? $0.label } ?? "No screen")
                .font(Theme.body(15, weight: .semibold))
                .foregroundStyle(Theme.ink)
                .lineLimit(2)
                .truncationMode(.middle)
            if let room = model.room, room.state == .done, !SampleScreen.isSample(room) {
                HStack(spacing: 6) {
                    let busy = model.rechecking.contains(room.id)
                    if model.canLookAgain || busy {
                        Button(busy ? "Looking again…" : "Look again") { model.recheck(room.id) }
                            .disabled(busy)
                            .help("After a fix: he looks at this screen again and ticks off what's gone. One Claude Code call, \(WebShot.costEstimate(screens: 1)).")
                    }
                    Button("Add a snag…") {
                        model.dismissMessage()
                        model.selectedSnag = nil
                        draft.start(on: room.id)
                    }
                    .disabled(!model.canAddSnag || draft.isOpen(on: room.id))
                    .help("Put a fault he missed on this screen's list yourself. It's marked as yours, and kept to mark him against when his rules change.")
                    .accessibilityLabel("Add a snag he missed")
                }
                .buttonStyle(PaperButtonStyle(prominent: false, small: true))
                // Each on one line at its own width: "Looking again…" is longer than "Look again".
                .lineLimit(1)
                .fixedSize()
                .padding(.top, 4)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 16)
        .padding(.top, 20)
        .padding(.bottom, 12)
    }

    @ViewBuilder private var list: some View {
        if let room = model.room {
            let shown = room.snags.filter { $0.status != .notASnag }
            if shown.isEmpty {
                VStack(spacing: 0) {
                VStack(spacing: 6) {
                    Text(emptyTitle(for: room))
                        .font(Theme.body(14, weight: .semibold))
                        .foregroundStyle(Theme.ink)
                    Text(emptyDetail(for: room))
                        .font(Theme.body(12))
                        .foregroundStyle(Theme.dimInk(contrast))
                        .multilineTextAlignment(.center)
                }
                .padding(24)
                .marksListContent()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                dismissed(in: room)
                    .marksListContent()
                }
            } else {
                ScrollViewReader { proxy in
                    Scroller {
                        VStack(spacing: 0) {
                            ForEach(shown) { snag in
                                SnagRow(number: room.number(of: snag.id) ?? 0, snag: snag, selected: snag.id == model.selectedSnag,
                                        select: { model.selectedSnag = snag.id },
                                        mark: { model.mark(snag.id, in: room.id, as: $0) })
                                    .id(snag.id)
                                Divider().overlay(Theme.rule)
                            }
                            // After the rows, in the same scroller, so opening it never squashes the list.
                            dismissed(in: room)
                        }
                        .marksListContent()
                    }
                    // A sticker picked on the screenshot brings its row into view.
                    .onChange(of: model.selectedSnag) { _, selected in
                        if let selected { proxy.scrollTo(selected, anchor: .center) }
                    }
                }
                .frame(maxHeight: .infinity)
            }
        } else {
            Spacer()
        }
    }

    /// What the owner dismissed on this screen, folded away under one line, each with Put back.
    @ViewBuilder private func dismissed(in room: Room) -> some View {
            let gone = model.dismissedSnags(in: room)
            if !gone.isEmpty {
                let open = dismissedOpen ?? preview.dismissedOpen
                VStack(alignment: .leading, spacing: 0) {
                    Button { dismissedOpen = !open } label: {
                        HStack(spacing: 6) {
                            Image(systemName: open ? "chevron.down" : "chevron.right")
                                .font(Theme.plain(9, weight: .bold))
                                .frame(width: 10)
                            Text("Dismissed")
                            Text("\(gone.count)")
                            Spacer(minLength: 0)
                        }
                        .font(Theme.body(11, weight: .medium))
                        .foregroundStyle(Theme.dimInk(contrast))
                        .frame(minHeight: 24)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help(open ? "Hide the snags you dismissed" : "Show the snags you dismissed on this screen")
                    .accessibilityLabel("Dismissed, \(gone.count) \(gone.count == 1 ? "snag" : "snags")")
                    .accessibilityValue(open ? "Expanded" : "Collapsed")
                    if open {
                        ForEach(gone) { snag in
                            HStack(alignment: .firstTextBaseline, spacing: 8) {
                                // Its number on this screen, so the gaps in the list above make sense.
                                Text("\(room.number(of: snag.id) ?? 0)")
                                    .font(Theme.label(11, weight: .semibold))
                                    .foregroundStyle(Theme.dimInk(contrast))
                                    .frame(minWidth: 16, alignment: .trailing)
                                Text(snag.title)
                                    .font(Theme.body(12, weight: .medium))
                                    .foregroundStyle(Theme.dimInk(contrast))
                                    .fixedSize(horizontal: false, vertical: true)
                                Spacer(minLength: 4)
                                Button("Put back") { model.putBack(snag) }
                                .buttonStyle(PaperButtonStyle(prominent: false, small: true))
                                .fixedSize()
                                .help("Back on the list as open. He'll raise it again on this job.")
                                .accessibilityLabel("Put back \(snag.title)")
                            }
                            .padding(.leading, 4)
                            .accessibilityElement(children: .contain)
                            .accessibilityLabel("Dismissed snag \(room.number(of: snag.id) ?? 0): \(snag.title)")
                            .padding(.vertical, 3)
                        }
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 6)
                .background(Theme.paper)
                .overlay(alignment: .top) { Rectangle().fill(Theme.rule).frame(height: 1) }
                .onChange(of: room.id) { _, _ in dismissedOpen = nil }
            }
    }

    /// How this screen stands, at the foot of the form.
    @ViewBuilder private var tally: some View {
        if let room = model.room, room.state == .done {
            let live = room.snags.filter { $0.status != .notASnag }
            if !live.isEmpty {
                let open = live.filter { $0.status == .open }
                HStack(spacing: 14) {
                    Text("This screen")
                        .font(Theme.body(11, weight: .medium))
                        .foregroundStyle(Theme.dimInk(contrast))
                    Spacer(minLength: 0)
                    TallyMark(colour: Theme.major, count: open.filter { $0.severity == .major }.count, name: "major")
                    TallyMark(colour: Theme.minor, count: open.filter { $0.severity == .minor }.count, name: "minor")
                    TallyMark(colour: Theme.fixed, count: live.filter { $0.status == .fixed }.count, name: "fixed")
                }
                .font(Theme.label(10, weight: .semibold))
                .padding(.horizontal, 16)
                .padding(.vertical, 9)
                .background(Theme.paper)
                .overlay(alignment: .top) { Rectangle().fill(Theme.rule).frame(height: 1) }
                .accessibilityElement(children: .combine)
            }
        }
    }

    private func emptyTitle(for room: Room) -> String {
        switch room.state {
        case .waiting: return room.isHeld ? "Stopped" : (model.heldUp?.title ?? "Waiting his turn")
        case .inspecting: return "Having a look"
        case .failed: return "Couldn't inspect this one"
        case .done: return "Nothing to send back"
        }
    }

    private func emptyDetail(for room: Room) -> String {
        switch room.state {
        case .waiting: return room.isHeld ? "Not looked at. Press Carry on, at the top, to inspect it." : (model.heldUp?.detail ?? "He does three screens at a time.")
        case .inspecting: return "Snags appear here as he finds them."
        case .failed: return "The reason is under the screenshot, with Try again."
        case .done: return "This screen passed."
        }
    }

    /// Put the owner's snag on the list, select it, and put the form away.
    private func addDraft(to roomID: Room.ID) {
        guard let fields = draft.fields(on: roomID),
              let id = model.addSnag(to: roomID, title: fields.title, detail: fields.detail,
                                     severity: fields.severity, at: fields.point) else { return }
        draft.close(on: roomID)
        model.selectedSnag = id
    }

    private var hasAgentNews: Bool { model.claimedCount > 0 || model.queriedCount > 0 || model.agentAtLimit }

    /// What a connected agent has said or used up, one line each, in one place.
    private var agentBanner: some View {
        VStack(alignment: .leading, spacing: 6) {
            if model.claimedCount > 0 {
                let count = model.claimedCount, rooms = model.claimedRoomCount
                bannerLine("Reported fixed: \(count)") {
                    Button(model.checkingClaims ? "Checking…" : "Check them") { model.checkClaims() }
                        .disabled(model.checkingClaims)
                        .help("He looks again at the \(rooms == 1 ? "screen" : "\(rooms) screens") with a reported fix and ticks off what's gone. A web page is loaded afresh from the job's local address. \(rooms == 1 ? "One Claude Code call" : "\(rooms) Claude Code calls"), \(WebShot.costEstimate(screens: rooms)).")
                    Button("Accept all") { model.acceptClaims() }
                        .disabled(model.checkingClaims)
                        .help("Tick them all off on the agent's word, without looking")
                }
            }
            if model.queriedCount > 0 {
                bannerLine("Queried: \(model.queriedCount)") {
                    Button("Agree with all") { model.agreeWithQueries() }
                        .help("Your agent doubts these are snags, each with its reason on the snag. This dismisses them all as not snags, and he won't raise them on this job again. To rule on one alone, use the buttons on that snag.")
                }
            }
            if model.agentAtLimit {
                bannerLine("Your agent has used its \(model.job.agentScreens) screens") {
                    Button("Allow \(Preferences.agentScreenLimit) more") { model.allowAgentMore() }
                        .help("He has inspected as many screens on this job as you allow an agent to ask for, and is refusing it. This lets it ask again, up to the same number. Change the number in Settings › Agents.")
                }
            }
        }
        .buttonStyle(PaperButtonStyle(prominent: false, small: true))
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.ink.opacity(0.06), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
    }

    private func bannerLine(_ text: String, @ViewBuilder buttons: () -> some View) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text(text)
                .font(Theme.body(12, weight: .semibold))
                .foregroundStyle(Theme.ink)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 4)
            HStack(spacing: 6) { buttons() }
                .lineLimit(1)
                .fixedSize()
        }
    }

    private var footer: some View {
        VStack(alignment: .leading, spacing: 7) {
            if hasAgentNews { agentBanner }
            if model.signedOff, let record = model.signOffRecord {
                VStack(alignment: .leading, spacing: 2) {
                    Text(record.lineInApp())
                        .font(Theme.body(12, weight: .semibold))
                        .foregroundStyle(Theme.fixedText)
                    if let counts = record.countsLine {
                        Text(counts)
                            .font(Theme.body(11, weight: .medium))
                            .foregroundStyle(Theme.dimInk(contrast))
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
                // Spelled out: selectable text merged with .combine left VoiceOver nothing to read.
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(record.spokenInApp())
                .accessibilityAddTraits(.isStaticText)
            }
            HStack(spacing: 6) {
                Button { model.copyJobSheet() } label: {
                    HStack(spacing: 5) {
                        Image(systemName: model.justCopied ? "checkmark" : "doc.on.doc")
                            .font(Theme.plain(12, weight: .semibold))
                            .frame(width: 15, height: 15)
                        if model.justCopied { Text("Copied") }
                    }
                    .foregroundStyle(model.justCopied ? Theme.fixedText : Theme.ink)
                }
                .animation(reduceMotion ? nil : .spring(response: 0.28, dampingFraction: 0.7), value: model.justCopied)
                .buttonStyle(PaperButtonStyle(prominent: false))
                .disabled(model.round.openCount == 0)
                .help("Copy the snag list as Markdown")
                .accessibilityLabel(model.justCopied ? "Snag list copied" : "Copy snag list")

                Button { model.exportReport() } label: {
                    Image(systemName: "square.and.arrow.up")
                        .font(Theme.plain(12, weight: .semibold))
                        .frame(width: 15, height: 15)
                        .foregroundStyle(Theme.ink)
                }
                .buttonStyle(PaperButtonStyle(prominent: false))
                .disabled(!model.canExportReport)
                .help("Export a report of this job: one HTML file with the screenshots in it")
                .accessibilityLabel("Export report")

                Button(handOverTitle) { model.handToClaude() }
                    .foregroundStyle(model.justHanded ? Theme.fixedText : Theme.ink)
                    .buttonStyle(PaperButtonStyle(prominent: false))
                    .lineLimit(1)
                    .fixedSize()
                    .disabled(model.round.openCount == 0)
                    .help(handOverHelp)

                Spacer(minLength: 0)

                // Only once there's something to sign off.
                if model.canSignOff {
                    Button("Sign off") { model.signOff() }
                        .buttonStyle(PaperButtonStyle(prominent: true))
                        .lineLimit(1)
                        .fixedSize()
                        .help("Every screen inspected, nothing open")
                }
            }
            // Where a Terminal hand-over opens, in plain sight, so one job's snags can't land in another's project.
            if handOverInTerminal {
                Text(destination)
                    .font(Theme.body(11, weight: .medium))
                    .foregroundStyle(Theme.dimInk(contrast))
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help(handOverHelp)
            }
        }
        .padding(12)
    }

    private var handOverTitle: String {
        if !handOverInTerminal, model.justHanded { return "Prompt copied" }
        let who = handOverInTerminal ? "Claude Code" : "your agent"
        let open = model.round.openCount
        return open > 0 ? "Hand \(open) to \(who)" : "Hand to \(who)"
    }

    private var destination: String {
        let job = model.job.displayName
        guard let folder = model.job.projectFolder else { return "\(job) → project folder not chosen yet" }
        let name = URL(fileURLWithPath: folder).lastPathComponent
        return Handoff.isFolder(folder) ? "\(job) → \(name)" : "\(job) → \(name) (not there any more)"
    }

    private var handOverHelp: String {
        guard handOverInTerminal else {
            return "Copies a prompt for this job. Paste it where your agent is working; it fetches the snags from Snag. Connect an agent, or switch to Terminal, in Settings › Agents."
        }
        if let folder = model.job.projectFolder {
            let name = URL(fileURLWithPath: folder).lastPathComponent
            guard Handoff.isFolder(folder) else {
                return "The project folder \(name) isn't there any more. You choose it again first."
            }
            return "Opens Claude Code in \(name), in Terminal, with this job's open snags. Change the folder from the job in the sidebar."
        }
        return "Opens Claude Code in this job's project with its open snags. You choose the project folder first."
    }
}

struct SnagRow: View {
    var number: Int
    var snag: Snag
    var selected: Bool
    var select: () -> Void
    var mark: (SnagStatus) -> Void
    @Environment(\.colorSchemeContrast) private var contrast

    private var severityName: String { snag.severity == .major ? "Major" : "Minor" }
    private var fixed: Bool { snag.status == .fixed }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            // The sticker, title and detail are one element: what the snag is.
            Button(action: select) {
                HStack(alignment: .top, spacing: 10) {
                    Sticker(number: number, severity: snag.severity, fixed: fixed, size: 20)
                        .padding(.top, 1)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(snag.title)
                            .font(Theme.body(13, weight: .semibold))
                            .foregroundStyle(Theme.ink)
                            .strikethrough(fixed, color: Theme.inkDim)
                            .fixedSize(horizontal: false, vertical: true)
                        // Severity in words too, not only the sticker's colour.
                        HStack(spacing: 6) {
                            Text(snag.kind.map { "\(severityName) · \($0)" } ?? severityName)
                            if snag.raisedByOwner {
                                Text(OwnerSnag.markInApp)
                                    .padding(.horizontal, 5)
                                    .padding(.vertical, 1)
                                    .background(Theme.ink.opacity(0.07), in: Capsule())
                            }
                        }
                        .font(Theme.body(10, weight: .medium))
                        .foregroundStyle(Theme.dimInk(contrast))
                        // The owner's own snags may have no detail.
                        if !snag.detail.isEmpty {
                            Text(snag.detail)
                                .font(Theme.body(12))
                                .foregroundStyle(Theme.dimInk(contrast))
                                .fixedSize(horizontal: false, vertical: true)
                                .padding(.top, 2)
                        }
                    }
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("\(number), \(severityName.lowercased())\(fixed ? ", fixed" : "")\(snag.raisedByOwner ? ", \(OwnerSnag.markInApp.lowercased())" : ""). \(snag.title). \(snag.detail)")
            .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
            .accessibilityActions {
                if fixed {
                    Button("Reopen") { mark(.open) }
                } else {
                    Button("Fixed") { mark(.fixed) }
                    Button("Not a snag") { mark(.notASnag) }
                }
            }
            VStack(alignment: .leading, spacing: 4) {
                if snag.isClaimed {
                    AgentNote(text: snag.claim?.isEmpty == false ? "Agent says fixed: \(snag.claim!)" : "Agent says fixed",
                              tint: Theme.fixed.opacity(0.18))
                        .help("Reported through Snag's MCP server. Look again to check it.")
                }
                if snag.isQueried {
                    AgentNote(text: "Agent queries this: \(snag.query ?? "")", tint: Theme.minor.opacity(0.2))
                        .help("Your agent doubts this is a snag. \"Not a snag\" agrees, and he won't raise it on this job again; \"Still a snag\" puts it back on the agent's list.")
                }
                HStack(spacing: 6) {
                    if snag.isQueried { Button("Still a snag") { mark(.open) } }
                    if fixed {
                        Button("Reopen") { mark(.open) }
                    } else {
                        Button("Fixed") { mark(.fixed) }
                        Button("Not a snag") { mark(.notASnag) }
                            .help("Dismiss it. He won't raise it on this job again, and it can become a rule for every job in Settings › Not a snag.")
                    }
                }
                .buttonStyle(PaperButtonStyle(prominent: false, small: true))
                .padding(.top, 2)
            }
            .padding(.leading, 32)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
        .background(selected ? Theme.tape.opacity(0.18) : .clear)
        .overlay(alignment: .leading) {
            if selected { Rectangle().fill(Theme.tape).frame(width: 3) }
        }
        // Written rows cover the form's lines; the blank part of the sheet keeps them.
        .background(Theme.paper)
        .contentShape(Rectangle())
        .onTapGesture(perform: select)
    }
}

/// What an agent said about a snag. A long note shows its first lines until it's asked for.
private struct AgentNote: View {
    var text: String
    var tint: Color
    @State private var expanded = false

    private var long: Bool { text.count > 150 }

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(text)
                .font(Theme.body(11, weight: .medium))
                .foregroundStyle(Theme.ink)
                .lineLimit(long && !expanded ? 3 : nil)
                .fixedSize(horizontal: false, vertical: true)
            if long {
                Button { expanded.toggle() } label: {
                    Text(expanded ? "Less" : "More")
                        .font(Theme.body(11, weight: .semibold))
                        .foregroundStyle(Theme.inkDim)
                        .frame(minWidth: 24, minHeight: 24, alignment: .leading)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 7)
        .padding(.vertical, 4)
        .background(tint, in: RoundedRectangle(cornerRadius: 5, style: .continuous))
    }
}

/// A dot and a count: "● 1 major".
private struct TallyMark: View {
    var colour: Color
    var count: Int
    var name: String

    var body: some View {
        HStack(spacing: 5) {
            Circle().fill(colour).frame(width: 7, height: 7)
            Text("\(count) \(name)").foregroundStyle(count == 0 ? Theme.inkDim : Theme.ink)
        }
    }
}

/// The printed lines of a form, showing wherever nothing has been written.
private struct FormLines: View {
    var body: some View {
        Canvas { context, size in
            var lines = Path()
            var y = Theme.formLineSpacing
            while y < size.height {
                lines.move(to: CGPoint(x: 16, y: y))
                lines.addLine(to: CGPoint(x: size.width - 16, y: y))
                y += Theme.formLineSpacing
            }
            context.stroke(lines, with: .color(Theme.formLine), lineWidth: 1)
        }
        .accessibilityHidden(true)
    }
}

struct PaperButtonStyle: ButtonStyle {
    var prominent: Bool
    var small = false
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(Theme.body(small ? 11 : 12, weight: .semibold))
            .foregroundStyle(prominent ? Theme.paper : Theme.ink)
            .padding(.horizontal, small ? 8 : 12)
            .padding(.vertical, small ? 4 : 7)
            // Small ones too are at least 24 points tall, to be easy to hit.
            .frame(minHeight: 24)
            .background(prominent ? Theme.ink : Theme.ink.opacity(configuration.isPressed ? 0.14 : 0.07),
                        in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            .opacity(enabled ? (configuration.isPressed ? 0.8 : 1) : 0.38)
            .contentShape(Rectangle())
    }
}

/// The snag list's own space, for finding where its rows end.
private enum ListSpace { static let name = "snagList" }

/// The lowest edge of anything written on the snag list, in its own space.
private struct ContentBottomKey: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}

private struct ListHeightKey: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}

private struct StampSizeKey: PreferenceKey {
    static let defaultValue: CGSize = .zero
    static func reduce(value: inout CGSize, nextValue: () -> CGSize) {
        let next = nextValue()
        if next != .zero { value = next }
    }
}

private extension View {
    /// Says where this part of the snag list ends, so the stamp keeps clear of it.
    func marksListContent() -> some View {
        background(GeometryReader { geometry in
            Color.clear.preference(key: ContentBottomKey.self, value: geometry.frame(in: .named(ListSpace.name)).maxY)
        })
    }
}

struct SignedOffStamp: View {
    /// How far it's turned, as a stamp pressed by hand.
    static let angle = Angle.degrees(-12)

    var body: some View {
        Text("SIGNED OFF")
            .font(Theme.label(30, weight: .heavy))
            .kerning(3)
            .foregroundStyle(Theme.fixed)
            .padding(.horizontal, 18)
            .padding(.vertical, 8)
            .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Theme.fixed, lineWidth: 4))
            .rotationEffect(Self.angle)
            .opacity(0.88)
            .allowsHitTesting(false)
            .accessibilityLabel("Signed off")
    }
}

/// Snags the owner is writing in, one per screen at most: shared by the snag list, where the form is,
/// and the stage, where a click marks the place. A draft stays until it is added or cancelled, so
/// moving to another screen and back loses nothing. Used on the main thread only.
final class SnagDraft: ObservableObject {
    struct Fields: Equatable {
        var title = ""
        var detail = ""
        var severity: Severity = .minor
        /// Where on the screenshot, as fractions of it from its top-left. Nil: the whole screen.
        var point: CGPoint?
    }

    @Published private(set) var drafts: [Room.ID: Fields] = [:]

    init(_ drafts: [Room.ID: Fields] = [:]) { self.drafts = drafts }

    func isOpen(on room: Room.ID?) -> Bool { room.map { drafts[$0] != nil } ?? false }
    func fields(on room: Room.ID) -> Fields? { drafts[room] }

    /// Opens the form on this screen, with what was typed there before if anything was.
    func start(on room: Room.ID) {
        if drafts[room] == nil { drafts[room] = Fields() }
    }

    func update(_ room: Room.ID, _ change: (inout Fields) -> Void) {
        guard var fields = drafts[room] else { return }
        change(&fields)
        drafts[room] = fields
    }

    /// Added or cancelled: gone.
    func close(on room: Room.ID) { drafts[room] = nil }

    func binding<Value>(_ room: Room.ID, _ path: WritableKeyPath<Fields, Value>, empty: Value) -> Binding<Value> {
        Binding(get: { self.drafts[room]?[keyPath: path] ?? empty },
                set: { value in self.update(room) { $0[keyPath: path] = value } })
    }
}

/// The owner writes in a snag he missed: what, more if they like, how bad, and where.
struct AddSnagForm: View {
    @ObservedObject var draft: SnagDraft
    var room: Room.ID
    var add: () -> Void
    @FocusState private var titleFocused: Bool
    @Environment(\.drawingToImage) private var drawingToImage
    @Environment(\.colorSchemeContrast) private var contrast

    private var fields: SnagDraft.Fields { draft.fields(on: room) ?? .init() }
    private var canAdd: Bool { !fields.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Add a snag")
                .font(Theme.body(13, weight: .semibold))
                .foregroundStyle(Theme.ink)
            labelled("Title") {
                box(text(draft.binding(room, \.title, empty: ""), label: "Title", limit: OwnerSnag.titleLimit)
                    .focused($titleFocused)
                    .onSubmit { if canAdd { add() } })
            }
            labelled("Detail (optional)") {
                box(text(draft.binding(room, \.detail, empty: ""), label: "Detail, optional", limit: OwnerSnag.detailLimit, lines: 2...4))
            }
            HStack(spacing: 10) {
                Text("Severity")
                    .font(Theme.body(11, weight: .medium))
                    .foregroundStyle(Theme.dimInk(contrast))
                HStack(spacing: 0) {
                    ForEach([Severity.minor, .major], id: \.self) { level in
                        Button(level == .major ? "Major" : "Minor") { draft.update(room) { $0.severity = level } }
                            .buttonStyle(SegmentStyle(on: fields.severity == level))
                            .accessibilityLabel(level == .major ? "Major" : "Minor")
                            .accessibilityAddTraits(fields.severity == level ? .isSelected : [])
                    }
                }
                .padding(2)
                .background(Theme.ink.opacity(0.07), in: Capsule())
                .accessibilityElement(children: .contain)
                .accessibilityLabel("Severity")
            }
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(fields.point == nil ? "Whole screen. Click the screenshot to mark a place." : "Marked on the screenshot. Click it again to move the mark.")
                    .font(Theme.body(11, weight: .medium))
                    .foregroundStyle(Theme.dimInk(contrast))
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                if fields.point != nil {
                    Button("Clear mark") { draft.update(room) { $0.point = nil } }
                        .buttonStyle(PaperButtonStyle(prominent: false, small: true))
                        .fixedSize()
                        .help("Take the mark off: the snag is about the whole screen")
                        .accessibilityLabel("Clear mark")
                }
            }
            HStack(spacing: 6) {
                Spacer(minLength: 0)
                Button("Cancel") { draft.close(on: room) }
                    .buttonStyle(PaperButtonStyle(prominent: false))
                    .keyboardShortcut(.cancelAction)
                    .accessibilityLabel("Cancel adding a snag")
                Button("Add snag") { add() }
                    .buttonStyle(PaperButtonStyle(prominent: true))
                    .keyboardShortcut(.defaultAction)
                    .disabled(!canAdd)
                    .accessibilityLabel("Add snag")
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .background(Theme.paper)
        // The paper is light whatever the window is, so the fields' cursor and selection must be too.
        .environment(\.colorScheme, .light)
        .onAppear { titleFocused = true }
    }

    private func labelled(_ name: String, @ViewBuilder field: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(name)
                .font(Theme.body(11, weight: .medium))
                .foregroundStyle(Theme.dimInk(contrast))
                .accessibilityHidden(true)
            field()
        }
    }

    private func box(_ field: some View) -> some View {
        field
            .font(Theme.body(13))
            .foregroundStyle(Theme.ink)
            .padding(.horizontal, 9)
            .padding(.vertical, 6)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.ink.opacity(0.05), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(Theme.ink.opacity(0.18), lineWidth: 1))
    }

    /// A real text field in the app, cut at `limit`; plain text when drawing to an image, where fields come out empty.
    @ViewBuilder private func text(_ value: Binding<String>, label: String, limit: Int,
                                   lines: ClosedRange<Int>? = nil) -> some View {
        if drawingToImage {
            Text(value.wrappedValue.isEmpty ? " " : value.wrappedValue)
                .foregroundStyle(Theme.ink)
                .fixedSize(horizontal: false, vertical: true)
        } else {
            Group {
                if let lines {
                    TextField("", text: value, axis: .vertical).lineLimit(lines)
                } else {
                    TextField("", text: value)
                }
            }
            .textFieldStyle(.plain)
            .onChange(of: value.wrappedValue) { _, new in
                if new.count > limit { value.wrappedValue = String(new.prefix(limit)) }
            }
            .accessibilityLabel(label)
        }
    }
}
