import SwiftUI
import SnagCore

/// One look: a blueprint for the site, cream paper for the snag list, round stickers for the faults.
enum Theme {
    // The site (blueprint).
    static let blueprint = Color(red: 0.07, green: 0.16, blue: 0.30)
    static let blueprintDeep = Color(red: 0.05, green: 0.11, blue: 0.22)
    static let gridLine = Color.white.opacity(0.06)
    static let gridLineStrong = Color.white.opacity(0.11)
    static let chalk = Color(red: 0.86, green: 0.92, blue: 1.0)
    static let chalkDim = Color(red: 0.86, green: 0.92, blue: 1.0).opacity(0.62)

    // The clipboard (paper).
    static let paper = Color(red: 0.97, green: 0.95, blue: 0.90)
    static let paperEdge = Color(red: 0.88, green: 0.85, blue: 0.78)
    static let ink = Color(red: 0.13, green: 0.14, blue: 0.17)
    /// 5.5:1 on the paper, 5.2:1 on a selected row.
    static let inkDim = Color(red: 0.13, green: 0.14, blue: 0.17).opacity(0.70)
    static let rule = Color(red: 0.13, green: 0.14, blue: 0.17).opacity(0.12)

    // Stickers.
    static let major = Color(red: 0.86, green: 0.20, blue: 0.18)
    static let minor = Color(red: 0.95, green: 0.62, blue: 0.10)
    static let fixed = Color(red: 0.18, green: 0.60, blue: 0.36)
    static let tape = Color(red: 0.36, green: 0.68, blue: 1.0)
    /// The sticker reds and greens are too light for words on the paper; these are their text shades.
    static let majorText = Color(red: 0.74, green: 0.16, blue: 0.14)
    static let fixedText = Color(red: 0.12, green: 0.48, blue: 0.28)
    /// A dark ring outside a sticker's white one, so it holds on a white screenshot.
    static let stickerRing = Color.black.opacity(0.35)
    /// Under the dashed tape, so the tape holds on a white screenshot.
    static let tapeShadow = blueprintDeep.opacity(0.6)
    /// "Clean" on the blueprint: the fixed green, lifted so it reads on dark blue.
    static let cleanOnBlueprint = Color(red: 0.45, green: 0.85, blue: 0.60)
    /// The speech bubble when it holds a problem.
    static let problemPaper = Color(red: 1.0, green: 0.90, blue: 0.86)
    /// The strip under the header that says changes aren't being saved: amber, faint, on the blueprint.
    static let warningStrip = minor.opacity(0.14)
    /// The metal clip at the top of the snag list.
    static let clipTop = Color(white: 0.82)
    static let clipBottom = Color(white: 0.58)
    /// The slot pressed into the clip, and the light catching its top edge.
    static let clipSlot = Color(white: 0.30)
    static let clipHighlight = Color.white.opacity(0.75)
    /// The dark line round the clip's edge.
    static let clipEdge = Color.black.opacity(0.25)

    /// The strip across the top that he walks along, and the sidebar.
    static let headerFill = Color(red: 0.04, green: 0.09, blue: 0.19).opacity(0.72)
    static let panelFill = Color(red: 0.04, green: 0.09, blue: 0.19).opacity(0.38)
    /// A drawn line between parts of the sheet.
    static let hairline = Color(red: 0.86, green: 0.92, blue: 1.0).opacity(0.16)
    /// Buttons drawn on the blueprint.
    static let chalkFill = Color.white.opacity(0.08)
    static let chalkFillPressed = Color.white.opacity(0.16)
    static let chalkFillHover = Color.white.opacity(0.12)
    /// The lines of the form on the snag list, where nothing is written yet.
    static let formLine = Color(red: 0.13, green: 0.14, blue: 0.17).opacity(0.07)
    static let formLineSpacing: CGFloat = 28
    /// Room left for the window's close, minimise and zoom buttons, which sit over the header.
    static let windowButtonsWidth: CGFloat = 78
    static let headerHeight: CGFloat = 56

    // The sample screen he brings on a first visit: a made-up plant app.
    static let sampleBackground = Color(red: 0.95, green: 0.96, blue: 0.93)
    static let sampleCard = Color.white
    static let sampleInk = Color(red: 0.10, green: 0.16, blue: 0.12)
    static let sampleInkDim = Color(red: 0.10, green: 0.16, blue: 0.12).opacity(0.55)
    static let sampleLeaf = Color(red: 0.16, green: 0.52, blue: 0.33)
    static let sampleSprout = Color(red: 0.47, green: 0.70, blue: 0.30)
    static let sampleMoss = Color(red: 0.30, green: 0.44, blue: 0.36)

    static func sticker(_ severity: Severity) -> Color {
        severity == .major ? major : minor
    }

    /// The numeral on a sticker: white on red and green, ink on amber, where white would fade.
    static func stickerNumeral(_ severity: Severity) -> Color {
        severity == .major ? .white : ink
    }

    // Increase Contrast: the dim and faint colours step up.
    static func dimChalk(_ contrast: ColorSchemeContrast) -> Color { contrast == .increased ? chalk : chalkDim }
    static func dimInk(_ contrast: ColorSchemeContrast) -> Color { contrast == .increased ? ink.opacity(0.85) : inkDim }
    static func line(_ contrast: ColorSchemeContrast) -> Color { contrast == .increased ? chalk.opacity(0.45) : hairline }
    /// The outline of a tile or thumbnail on the blueprint.
    static func tileStroke(_ contrast: ColorSchemeContrast, normal: Double = 0.22) -> Color {
        chalk.opacity(contrast == .increased ? 0.5 : normal)
    }

    static func label(_ size: CGFloat, weight: Font.Weight = .regular) -> Font {
        .system(size: size, weight: weight, design: .monospaced)
    }

    static func body(_ size: CGFloat, weight: Font.Weight = .regular) -> Font {
        .system(size: size, weight: weight, design: .rounded)
    }

    /// The small cross that puts a message away.
    static let dismissGlyph = Font.system(size: 10, weight: .bold)
    /// The tick on a fixed sticker.
    static func stickerTick(_ size: CGFloat) -> Font { .system(size: size * 0.46, weight: .heavy) }
    /// The plain system face: symbols beside words, and Settings, which is drawn as a system form.
    static func plain(_ size: CGFloat, weight: Font.Weight = .regular) -> Font { .system(size: size, weight: weight) }
}

/// Blueprint paper: a fine grid with a heavier line every fifth square.
struct BlueprintBackground: View {
    var body: some View {
        Canvas { context, size in
            context.fill(Path(CGRect(origin: .zero, size: size)), with: .linearGradient(
                Gradient(colors: [Theme.blueprint, Theme.blueprintDeep]),
                startPoint: .zero, endPoint: CGPoint(x: 0, y: size.height)))
            let step: CGFloat = 16
            var fine = Path(), strong = Path()
            var index = 0
            var x: CGFloat = 0
            while x <= size.width {
                var line = Path(); line.move(to: CGPoint(x: x, y: 0)); line.addLine(to: CGPoint(x: x, y: size.height))
                if index % 5 == 0 { strong.addPath(line) } else { fine.addPath(line) }
                x += step; index += 1
            }
            index = 0
            var y: CGFloat = 0
            while y <= size.height {
                var line = Path(); line.move(to: CGPoint(x: 0, y: y)); line.addLine(to: CGPoint(x: size.width, y: y))
                if index % 5 == 0 { strong.addPath(line) } else { fine.addPath(line) }
                y += step; index += 1
            }
            context.stroke(fine, with: .color(Theme.gridLine), lineWidth: 1)
            context.stroke(strong, with: .color(Theme.gridLineStrong), lineWidth: 1)
        }
        .accessibilityHidden(true)
    }
}

/// A round numbered sticker, the kind a snagger leaves on a wall.
struct Sticker: View {
    var number: Int
    var colour: Color
    var numeral: Color
    var size: CGFloat = 22
    var ticked = false

    /// A snag's sticker: red or amber by severity, green and ticked once fixed.
    init(number: Int, severity: Severity, fixed: Bool = false, size: CGFloat = 22) {
        self.number = number
        self.colour = fixed ? Theme.fixed : Theme.sticker(severity)
        self.numeral = fixed ? .white : Theme.stickerNumeral(severity)
        self.size = size
        self.ticked = fixed
    }

    /// A plain green tick, for a clean screen.
    static func clean(size: CGFloat = 20) -> Sticker {
        Sticker(number: 0, severity: .major, fixed: true, size: size)
    }

    var body: some View {
        ZStack {
            Circle().fill(colour)
            Circle().strokeBorder(Color.white.opacity(0.9), lineWidth: size > 20 ? 2 : 1.5)
            if ticked {
                Image(systemName: "checkmark").font(Theme.stickerTick(size)).foregroundStyle(numeral)
            } else {
                Text("\(number)").font(Theme.label(size * 0.5, weight: .bold)).foregroundStyle(numeral)
            }
        }
        .frame(width: size, height: size)
        .padding(1)
        .overlay(Circle().strokeBorder(Theme.stickerRing, lineWidth: 1))
        .shadow(color: .black.opacity(0.35), radius: 2, y: 1)
    }
}

/// A scroll view in the app; a plain stack when drawing to an image, where scroll views come out empty.
struct Scroller<Content: View>: View {
    @Environment(\.drawingToImage) private var drawingToImage
    @ViewBuilder var content: Content

    var body: some View {
        if drawingToImage {
            // Held to the room it's given and cut off at the bottom, as a scroll view would be.
            VStack(spacing: 0) { content.fixedSize(horizontal: false, vertical: true); Spacer(minLength: 0) }
                .frame(minHeight: 0, maxHeight: .infinity, alignment: .top)
                .clipped()
        } else {
            ScrollView { content }
        }
    }
}

/// A lazy stack in the app, so long lists only build the rows in view; every row when drawing to an image.
struct LazyStack<Content: View>: View {
    var spacing: CGFloat? = nil
    @ViewBuilder var content: Content
    @Environment(\.drawingToImage) private var drawingToImage

    var body: some View {
        if drawingToImage {
            VStack(alignment: .leading, spacing: spacing) { content }
        } else {
            LazyVStack(alignment: .leading, spacing: spacing) { content }
        }
    }
}

private struct DrawingToImageKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    var drawingToImage: Bool {
        get { self[DrawingToImageKey.self] }
        set { self[DrawingToImageKey.self] = newValue }
    }
}
