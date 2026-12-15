import SwiftUI
import SnagCore

/// The screenshot being inspected, with a sticker on every open snag.
struct StageView: View {
    @ObservedObject var model: AppModel
    /// While the owner writes in a snag, a click on the screenshot marks where it is.
    @ObservedObject var draft: SnagDraft
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        Group {
            if let room = model.room, let image = ImageCache.stageImage(at: room.imagePath) {
                VStack(spacing: 10) {
                    Image(nsImage: image)
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                        .overlay { StickerLayer(room: room, selected: model.selectedSnag) { model.selectedSnag = $0 } }
                        .overlay { if draft.isOpen(on: room.id) { PlaceMarker(draft: draft, room: room.id, number: room.snags.count + 1) } }
                        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(Theme.chalk.opacity(0.35), lineWidth: 1))
                        .shadow(color: .black.opacity(0.35), radius: 14, y: 6)
                    caption(for: room)
                }
                .padding(.horizontal, 24)
                .padding(.top, 20)
                .padding(.bottom, 18)
            } else if let room = model.room {
                // The file has been moved or deleted since it was added.
                VStack(spacing: 10) {
                    Text("This screenshot isn't there any more")
                        .font(Theme.body(14, weight: .semibold))
                        .foregroundStyle(Theme.chalk)
                    Text(room.imagePath)
                        .font(Theme.body(12))
                        .foregroundStyle(Theme.dimChalk(contrast))
                        .lineLimit(2)
                        .truncationMode(.middle)
                        .textSelection(.enabled)
                    Button("Remove from job") { model.remove(room.id) }
                        .buttonStyle(ChalkButtonStyle())
                }
                .padding(24)
            } else {
                Text("Pick a screen from the sidebar")
                    .font(Theme.body(13))
                    .foregroundStyle(Theme.dimChalk(contrast))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    @ViewBuilder private func caption(for room: Room) -> some View {
        switch room.state {
        case .failed(let why):
            HStack(spacing: 10) {
                Text(why).font(Theme.body(12)).foregroundStyle(Theme.chalk).lineLimit(3).textSelection(.enabled)
                Button("Try again") { model.retry(room.id) }.buttonStyle(ChalkButtonStyle())
                let failed = model.round.failedCount
                if failed > 1 {
                    Button("Try all \(failed) again") { model.retryFailed() }
                        .buttonStyle(ChalkButtonStyle())
                        .help("Inspect every screen that couldn't be inspected")
                }
            }
        case .inspecting:
            captionText(SampleScreen.isSample(room) ? "His sample screen. Looking…" : "Looking…", colour: Theme.tape)
        case .waiting:
            captionText(room.isHeld ? "Stopped" : (model.heldUp?.title ?? "Waiting his turn"), colour: Theme.dimChalk(contrast))
        case .done:
            // The sidebar and the snag list name the screen; this says which file it is.
            captionText(SampleScreen.isSample(room) ? "His sample screen" : room.label, colour: Theme.dimChalk(contrast))
        }
    }

    private func captionText(_ text: String, colour: Color) -> some View {
        Text(text)
            .font(Theme.body(11, weight: .medium))
            .foregroundStyle(colour)
            .lineLimit(1)
            .truncationMode(.middle)
    }
}

struct StickerLayer: View {
    var room: Room
    var selected: Snag.ID?
    var select: (Snag.ID) -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// Closer than this, two stickers sit on top of each other.
    private static let spacing: CGFloat = 26

    var body: some View {
        GeometryReader { geometry in
            let size = geometry.size
            let spots = Self.spots(for: room.snags, in: size)
            ForEach(room.snags) { snag in
                // The one numbering, shared with the snag list.
                let number = room.number(of: snag.id) ?? 0
                if snag.status != .notASnag {
                    let spot = spots[snag.id]
                    let isSelected = snag.id == selected
                    let fixed = snag.status == .fixed
                    if isSelected {
                        // Tape round the region he means, over a dark line so it holds on a white screen.
                        let tape = RoundedRectangle(cornerRadius: 3)
                        ZStack {
                            tape.fill(Theme.tape.opacity(0.12))
                            tape.strokeBorder(Theme.tapeShadow, lineWidth: 3)
                            tape.strokeBorder(Theme.tape, style: StrokeStyle(lineWidth: 2, dash: [6, 4]))
                        }
                        .frame(width: max(snag.box.w * size.width, 12), height: max(snag.box.h * size.height, 12))
                        .position(x: snag.box.centre.x * size.width, y: snag.box.centre.y * size.height)
                        .allowsHitTesting(false)
                    }
                    // A snag about the whole screen has no place to stick a sticker; selected, the tape goes round it all.
                    if let spot {
                        Button { select(snag.id) } label: {
                            Sticker(number: number, severity: snag.severity, fixed: fixed, size: isSelected ? 28 : 22)
                        }
                        .buttonStyle(.plain)
                        .position(spot)
                        .transition(reduceMotion ? .opacity : .scale(scale: 0.2).combined(with: .opacity))
                        .accessibilityLabel("Snag \(number), \(snag.severity == .major ? "major" : "minor"): \(snag.title)\(fixed ? ", fixed" : "")")
                        .accessibilityValue(isSelected ? "Selected" : "")
                    }
                }
            }
        }
    }

    /// Where each sticker sits: at its snag's corner, inside the image, and moved along if it would
    /// land on one already placed.
    static func spots(for snags: [Snag], in size: CGSize) -> [Snag.ID: CGPoint] {
        let inset: CGFloat = 14
        func clampX(_ x: CGFloat) -> CGFloat { min(max(x, inset), max(size.width - inset, inset)) }
        func clampY(_ y: CGFloat) -> CGFloat { min(max(y, inset), max(size.height - inset, inset)) }
        var placed: [CGPoint] = []
        var spots: [Snag.ID: CGPoint] = [:]
        func clear(_ point: CGPoint) -> Bool {
            placed.allSatisfy { hypot($0.x - point.x, $0.y - point.y) >= spacing }
        }
        for snag in snags where snag.status != .notASnag && !snag.box.isWhole {
            let start = CGPoint(x: clampX(snag.box.x * size.width), y: clampY(snag.box.y * size.height))
            var spot = start
            if !clear(spot) {
                // Along to the right a sticker at a time, then to the left if the edge comes first.
                var tries: [CGFloat] = []
                for step in 1...6 {
                    let along = CGFloat(step) * spacing
                    tries.append(start.x + along)
                    tries.append(start.x - along)
                }
                tries = tries.filter { x in x >= inset && x <= size.width - inset }
                if let x = tries.first(where: { clear(CGPoint(x: $0, y: start.y)) }) {
                    spot = CGPoint(x: x, y: start.y)
                } else {
                    spot = CGPoint(x: clampX(start.x + spacing), y: start.y)
                }
            }
            placed.append(spot)
            spots[snag.id] = spot
        }
        return spots
    }
}

/// Over the screenshot while the owner writes in a snag: a click marks where it is, and a sticker
/// shows the place, numbered as it will be.
private struct PlaceMarker: View {
    @ObservedObject var draft: SnagDraft
    var room: Room.ID
    var number: Int

    private var fields: SnagDraft.Fields? { draft.fields(on: room) }

    var body: some View {
        GeometryReader { geometry in
            let size = geometry.size
            ZStack(alignment: .topLeading) {
                Theme.tape.opacity(0.06)
                    .contentShape(Rectangle())
                    .onTapGesture(coordinateSpace: .local) { at in
                        guard size.width > 0, size.height > 0 else { return }
                        let point = CGPoint(x: min(max(at.x / size.width, 0), 1), y: min(max(at.y / size.height, 0), 1))
                        draft.update(room) { $0.point = point }
                    }
                    // A place can only be marked with the pointer, so it isn't offered as a button to
                    // press: without a mark the snag is about the whole screen, which says so.
                    .accessibilityElement()
                    .accessibilityLabel("Screenshot. Click with the pointer to mark where the snag is; without a mark it is about the whole screen.")
                    .accessibilityAddTraits(.isImage)
                if let point = fields?.point {
                    // Where the sticker will sit once it's added: at the corner of the region round the click.
                    let box = Box.around(x: point.x, y: point.y)
                    Sticker(number: number, severity: fields?.severity ?? .minor, size: 24)
                        .position(x: min(max(box.x * size.width, 14), size.width - 14), y: min(max(box.y * size.height, 14), size.height - 14))
                        .allowsHitTesting(false)
                        .accessibilityLabel("Marked place for the new snag")
                }
            }
        }
    }
}
