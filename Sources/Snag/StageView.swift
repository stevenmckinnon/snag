import SwiftUI
import SnagCore

/// The screenshot being inspected, with a sticker on every open snag.
struct StageView: View {
    @ObservedObject var model: AppModel

    var body: some View {
        Group {
            if let room = model.room, let image = ImageCache.image(at: room.imagePath) {
                VStack(spacing: 10) {
                    Image(nsImage: image)
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                        .overlay { StickerLayer(room: room, selected: model.selectedSnag) { model.selectedSnag = $0 } }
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
                        .foregroundStyle(Theme.chalkDim)
                        .lineLimit(2)
                        .truncationMode(.middle)
                        .textSelection(.enabled)
                    Button("Remove from walk-round") { model.remove(room.id) }
                        .buttonStyle(ChalkButtonStyle())
                }
                .padding(24)
            } else {
                Text("Pick a screen from the sidebar")
                    .font(Theme.body(13))
                    .foregroundStyle(Theme.chalkDim)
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
            Text(SampleScreen.isSample(room) ? "HIS SAMPLE SCREEN · LOOKING…" : "LOOKING…")
                .font(Theme.label(11, weight: .semibold)).kerning(1.4).foregroundStyle(Theme.tape)
        case .waiting:
            Text(model.heldUp?.caption ?? "WAITING HIS TURN").font(Theme.label(11, weight: .semibold)).kerning(1.4).foregroundStyle(Theme.chalkDim)
        case .done:
            // The sidebar and the snag list name the screen; this says which file it is.
            Text(SampleScreen.isSample(room) ? "HIS SAMPLE SCREEN · TRY FIXED AND NOT A SNAG, THEN SHOW HIM YOURS" : room.label.uppercased())
                .font(Theme.label(11, weight: .semibold))
                .kerning(1.2)
                .foregroundStyle(Theme.chalkDim)
                .lineLimit(1)
                .truncationMode(.middle)
        }
    }
}

struct StickerLayer: View {
    var room: Room
    var selected: Snag.ID?
    var select: (Snag.ID) -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        GeometryReader { geometry in
            let size = geometry.size
            ForEach(Array(room.snags.enumerated()), id: \.element.id) { index, snag in
                if snag.status != .notASnag {
                    let isSelected = snag.id == selected
                    let colour = snag.status == .fixed ? Theme.fixed : Theme.sticker(snag.severity)
                    if isSelected {
                        // Tape round the region he means.
                        RoundedRectangle(cornerRadius: 3)
                            .strokeBorder(style: StrokeStyle(lineWidth: 2, dash: [6, 4]))
                            .foregroundStyle(Theme.tape)
                            .background(Theme.tape.opacity(0.12))
                            .frame(width: max(snag.box.w * size.width, 12), height: max(snag.box.h * size.height, 12))
                            .position(x: snag.box.centre.x * size.width, y: snag.box.centre.y * size.height)
                            .allowsHitTesting(false)
                    }
                    Sticker(number: index + 1, colour: colour, size: isSelected ? 28 : 22, ticked: snag.status == .fixed)
                        .position(
                            x: min(max(snag.box.x * size.width, 14), size.width - 14),
                            y: min(max(snag.box.y * size.height, 14), size.height - 14))
                        .transition(reduceMotion ? .opacity : .scale(scale: 0.2).combined(with: .opacity))
                        .onTapGesture { select(snag.id) }
                        .accessibilityLabel("Snag \(index + 1): \(snag.title)")
                        .accessibilityAddTraits(.isButton)
                }
            }
        }
    }
}
