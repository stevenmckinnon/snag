import SwiftUI
import SnagCore

/// The snag list for the selected screen, on his clipboard.
struct ClipboardView: View {
    @ObservedObject var model: AppModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage("handOverInTerminal") private var handOverInTerminal = false

    var body: some View {
        VStack(spacing: 0) {
            clip
            VStack(alignment: .leading, spacing: 0) {
                header
                Divider().overlay(Theme.rule)
                list
                    .background(FormLines())
                tally
                Divider().overlay(Theme.rule)
                footer
            }
            .background(Theme.paper)
            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
            .shadow(color: .black.opacity(0.35), radius: 12, y: 6)
            .overlay(alignment: .center) {
                if model.signedOff {
                    SignedOffStamp()
                        .transition(reduceMotion ? .opacity : .scale(scale: 1.7).combined(with: .opacity))
                }
            }
            .animation(reduceMotion ? .easeOut(duration: 0.15) : .spring(response: 0.28, dampingFraction: 0.62), value: model.signedOff)
        }
    }

    /// The metal clip at the top of the board.
    private var clip: some View {
        RoundedRectangle(cornerRadius: 4, style: .continuous)
            .fill(LinearGradient(colors: [Theme.clipTop, Theme.clipBottom], startPoint: .top, endPoint: .bottom))
            .frame(width: 96, height: 18)
            .overlay(RoundedRectangle(cornerRadius: 4, style: .continuous).strokeBorder(Color.black.opacity(0.25), lineWidth: 1))
            .offset(y: 8)
            .zIndex(1)
            .accessibilityHidden(true)
    }

    private var header: some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 3) {
                Text("SNAG LIST")
                    .font(Theme.label(11, weight: .bold))
                    .kerning(1.6)
                    .foregroundStyle(Theme.inkDim)
                Text(model.room.map { $0.screen ?? $0.label } ?? "No screen")
                    .font(Theme.body(15, weight: .semibold))
                    .foregroundStyle(Theme.ink)
                    .lineLimit(2)
                    .truncationMode(.middle)
                if let room = model.room, room.state == .done, !SampleScreen.isSample(room) {
                    HStack(spacing: 6) {
                        if !room.openSnags.isEmpty {
                            let busy = model.rechecking.contains(room.id)
                            Button(busy ? "Looking again…" : "Look again") { model.recheck(room.id) }
                                .disabled(busy)
                                .keyboardShortcut("r", modifiers: .command)
                                .help("After a fix: he looks at this screen again and ticks off what's gone (⌘R)")
                        }
                        Button("He missed one…") { model.reportMissed() }
                            .help("Tell him about a fault on this screen he didn't raise. It's kept to mark him against when his rules change.")
                    }
                    .buttonStyle(PaperButtonStyle(prominent: false, small: true))
                    // Each on one line at its own width: "Looking again…" is longer than "Look again".
                    .lineLimit(1)
                    .fixedSize()
                    .padding(.top, 4)
                }
            }
            Spacer()
            VStack(alignment: .trailing, spacing: 3) {
                Text("OPEN, ALL SCREENS")
                    .font(Theme.label(9, weight: .semibold))
                    .kerning(1.0)
                    .foregroundStyle(Theme.inkDim)
                Text("\(model.round.openCount)")
                    .font(Theme.label(18, weight: .bold))
                    .foregroundStyle(allClear ? Theme.fixed : Theme.ink)
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 20)
        .padding(.bottom, 12)
    }

    @ViewBuilder private var list: some View {
        if let room = model.room {
            let shown = Array(room.snags.enumerated()).filter { $0.element.status != .notASnag }
            if shown.isEmpty {
                VStack(spacing: 6) {
                    Text(emptyTitle(for: room))
                        .font(Theme.body(14, weight: .semibold))
                        .foregroundStyle(Theme.ink)
                    Text(emptyDetail(for: room))
                        .font(Theme.body(12))
                        .foregroundStyle(Theme.inkDim)
                        .multilineTextAlignment(.center)
                }
                .padding(24)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                Scroller {
                    VStack(spacing: 0) {
                        ForEach(shown, id: \.element.id) { index, snag in
                            SnagRow(number: index + 1, snag: snag, selected: snag.id == model.selectedSnag,
                                    select: { model.selectedSnag = snag.id },
                                    mark: { model.mark(snag.id, in: room.id, as: $0) })
                            Divider().overlay(Theme.rule)
                        }
                    }
                }
                .frame(maxHeight: .infinity)
            }
        } else {
            Spacer()
        }
    }

    /// How this screen stands, at the foot of the form.
    @ViewBuilder private var tally: some View {
        if let room = model.room, room.state == .done {
            let live = room.snags.filter { $0.status != .notASnag }
            if !live.isEmpty {
                let open = live.filter { $0.status == .open }
                HStack(spacing: 14) {
                    Text("THIS SCREEN")
                        .kerning(1.0)
                        .foregroundStyle(Theme.inkDim)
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
        case .waiting: return model.heldUp?.title ?? "Waiting his turn"
        case .inspecting: return "Having a look"
        case .failed: return "Couldn't inspect this one"
        case .done: return "Nothing to send back"
        }
    }

    private func emptyDetail(for room: Room) -> String {
        switch room.state {
        case .waiting: return model.heldUp?.detail ?? "He does three screens at a time."
        case .inspecting: return "Snags appear here as he finds them."
        case .failed: return "The reason is under the screenshot, with Try again."
        case .done: return "This screen passed."
        }
    }

    private var footer: some View {
        VStack(alignment: .leading, spacing: 7) {
            if model.agentAtLimit {
                HStack(spacing: 6) {
                    Label("Your agent has had its \(model.job.agentScreens) screens", systemImage: "hand.raised")
                        .font(Theme.body(12, weight: .semibold))
                        .foregroundStyle(Theme.ink)
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    Button("Allow more") { model.allowAgentMore() }
                        .fixedSize()
                        .help("He has inspected as many screens on this job as you allow an agent to ask for, and is refusing it. This lets it ask again, up to the same number. Change the number in Settings › Agents.")
                }
                .buttonStyle(PaperButtonStyle(prominent: false, small: true))
                .lineLimit(1)
                .padding(.horizontal, 8)
                .padding(.vertical, 6)
                .background(Theme.major.opacity(0.14), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
            }
            if model.queriedCount > 0 {
                HStack(spacing: 6) {
                    Label("Agent queries \(model.queriedCount)", systemImage: "questionmark.bubble")
                        .font(Theme.body(12, weight: .semibold))
                        .foregroundStyle(Theme.ink)
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    Button("Agree with all") { model.agreeWithQueries() }
                        .fixedSize()
                        .help("Your agent doubts these are snags, each with its reason on the snag. This dismisses them all as not snags, and he won't raise them on this job again. To rule on one alone, use the buttons on that snag.")
                }
                .buttonStyle(PaperButtonStyle(prominent: false, small: true))
                .lineLimit(1)
                .padding(.horizontal, 8)
                .padding(.vertical, 6)
                .background(Theme.minor.opacity(0.18), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
            }
            if model.claimedCount > 0 {
                let rooms = model.claimedRoomCount
                HStack(spacing: 6) {
                    Label("Agent says \(model.claimedCount) fixed", systemImage: "wrench.and.screwdriver")
                        .font(Theme.body(12, weight: .semibold))
                        .foregroundStyle(Theme.ink)
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    Button(model.checkingClaims ? "Checking…" : "Check them") { model.checkClaims() }
                        .fixedSize()
                        .disabled(model.checkingClaims)
                        .help("He looks again at the \(rooms == 1 ? "screen" : "\(rooms) screens") with a reported fix and ticks off what's gone. A web page is loaded afresh from the job's local address. \(rooms == 1 ? "One Claude Code call" : "\(rooms) Claude Code calls"), \(WebShot.costEstimate(screens: rooms)).")
                    Button("Accept all") { model.acceptClaims() }
                        .fixedSize()
                        .disabled(model.checkingClaims)
                        .help("Tick them all off on the agent's word, without looking")
                }
                .buttonStyle(PaperButtonStyle(prominent: false, small: true))
                .lineLimit(1)
                .padding(.horizontal, 8)
                .padding(.vertical, 6)
                .background(Theme.fixed.opacity(0.16), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
            }
            HStack(spacing: 6) {
                Button { model.copyJobSheet() } label: {
                    HStack(spacing: 5) {
                        Image(systemName: model.justCopied ? "checkmark" : "doc.on.doc")
                            .font(.system(size: 12, weight: .semibold))
                            .frame(width: 15, height: 15)
                        if model.justCopied { Text("Copied") }
                    }
                    .foregroundStyle(model.justCopied ? Theme.fixed : Theme.ink)
                }
                .animation(reduceMotion ? nil : .spring(response: 0.28, dampingFraction: 0.7), value: model.justCopied)
                .buttonStyle(PaperButtonStyle(prominent: false))
                .disabled(model.round.openCount == 0)
                .help("Copy every open snag as Markdown")
                .accessibilityLabel(model.justCopied ? "Job sheet copied" : "Copy job sheet")

                Button(handOverTitle) { model.handToClaude() }
                    .foregroundStyle(model.justHanded ? Theme.fixed : Theme.ink)
                    .buttonStyle(PaperButtonStyle(prominent: false))
                    .lineLimit(1)
                    .fixedSize()
                    .disabled(model.round.openCount == 0)
                    .help(handOverHelp)

                Spacer(minLength: 0)

                Button("Sign off") { model.signOff() }
                    .buttonStyle(PaperButtonStyle(prominent: true))
                    .lineLimit(1)
                    .fixedSize()
                    .disabled(!model.round.canSignOff || model.signedOff)
                    .help(model.round.canSignOff ? "Every screen inspected, nothing open" : "Sign off once every screen is inspected and no snags are open")
            }
            // Where a hand-over goes, in plain sight, so one job's snags can't land in another's project.
            Text(destination)
                .font(Theme.label(9, weight: .semibold))
                .kerning(0.8)
                .foregroundStyle(Theme.inkDim)
                .lineLimit(1)
                .truncationMode(.middle)
                .help(handOverHelp)
        }
        .padding(12)
    }

    private var handOverTitle: String {
        if handOverInTerminal { return "Hand to Claude Code" }
        return model.justHanded ? "Prompt copied" : "Hand to your agent"
    }

    private var destination: String {
        let job = model.job.displayName.uppercased()
        guard handOverInTerminal else { return "\(job)  →  ANY AGENT CONNECTED TO SNAG" }
        guard let folder = model.job.projectFolder else { return "\(job)  →  PROJECT FOLDER NOT CHOSEN YET" }
        let name = URL(fileURLWithPath: folder).lastPathComponent
        return Handoff.isFolder(folder) ? "\(job)  →  \(name)" : "\(job)  →  \(name) (NOT THERE ANY MORE)"
    }

    /// Green only once every screen has been looked at and nothing is open, not while he's still looking.
    private var allClear: Bool {
        model.round.openCount == 0 && !model.round.rooms.isEmpty && model.round.inspectedCount == model.round.rooms.count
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

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Sticker(number: number, colour: snag.status == .fixed ? Theme.fixed : Theme.sticker(snag.severity), size: 20, ticked: snag.status == .fixed)
                .padding(.top, 1)
            VStack(alignment: .leading, spacing: 4) {
                Text(snag.title)
                    .font(Theme.body(13, weight: .semibold))
                    .foregroundStyle(Theme.ink)
                    .strikethrough(snag.status == .fixed, color: Theme.inkDim)
                    .fixedSize(horizontal: false, vertical: true)
                Text(snag.detail)
                    .font(Theme.body(12))
                    .foregroundStyle(Theme.inkDim)
                    .fixedSize(horizontal: false, vertical: true)
                if snag.isClaimed {
                    AgentNote(text: snag.claim?.isEmpty == false ? "Agent says fixed: \(snag.claim!)" : "Agent says fixed",
                              icon: "wrench.and.screwdriver", tint: Theme.fixed.opacity(0.18))
                        .help("Reported through Snag's MCP server. Look again to check it.")
                }
                if snag.isQueried {
                    AgentNote(text: "Agent queries this: \(snag.query ?? "")", icon: "questionmark.bubble", tint: Theme.minor.opacity(0.2))
                        .help("Your agent doubts this is a snag. \"Not a snag\" agrees, and he won't raise it on this job again; \"Still a snag\" puts it back on the agent's list.")
                }
                HStack(spacing: 6) {
                    if snag.isQueried { Button("Still a snag") { mark(.open) } }
                    if snag.status == .fixed {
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
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
        .background(selected ? Theme.tape.opacity(0.14) : .clear)
        // Written rows cover the form's lines; the blank part of the sheet keeps them.
        .background(Theme.paper)
        .contentShape(Rectangle())
        .onTapGesture(perform: select)
    }
}

/// What an agent said about a snag. A long note shows its first lines until it's asked for.
private struct AgentNote: View {
    var text: String
    var icon: String
    var tint: Color
    @State private var expanded = false

    private var long: Bool { text.count > 150 }

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Label(text, systemImage: icon)
                .font(Theme.body(11, weight: .medium))
                .foregroundStyle(Theme.ink)
                .lineLimit(long && !expanded ? 3 : nil)
                .fixedSize(horizontal: false, vertical: true)
            if long {
                Button(expanded ? "Less" : "More") { expanded.toggle() }
                    .buttonStyle(.plain)
                    .font(Theme.body(11, weight: .semibold))
                    .foregroundStyle(Theme.inkDim)
                    .padding(.leading, 22)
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
        .opacity(count == 0 ? 0.55 : 1)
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
            .background(prominent ? Theme.ink : Theme.ink.opacity(configuration.isPressed ? 0.14 : 0.07),
                        in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            .opacity(enabled ? (configuration.isPressed ? 0.8 : 1) : 0.38)
            .contentShape(Rectangle())
    }
}

struct SignedOffStamp: View {
    var body: some View {
        Text("SIGNED OFF")
            .font(Theme.label(30, weight: .heavy))
            .kerning(3)
            .foregroundStyle(Theme.fixed)
            .padding(.horizontal, 18)
            .padding(.vertical, 8)
            .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Theme.fixed, lineWidth: 4))
            .rotationEffect(.degrees(-12))
            .opacity(0.88)
            .allowsHitTesting(false)
            .accessibilityLabel("Signed off")
    }
}
