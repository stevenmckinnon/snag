import AppKit
import SwiftUI
import SnagCore

/// The installer window's background: the blueprint, him between the app and the Applications
/// folder, and a dimension arrow from one to the other. Drawn in code, like the icon.
///
/// `Snag --dmg-background-render out.png` writes `out.png` (660 × 440) and `out@2x.png`;
/// scripts/make-dmg.sh uses them (packaging/dmg/). The window shows the top 660 × 400 points; the
/// rest covers a Finder whose title bar is shorter than expected.
///
/// The layout must match packaging/dmg/settings.py: 128-point icons centred at `appIcon` and
/// `applications`. Finder writes their names in black on a light Mac and white on a dark one, so
/// each name sits on a mid-blue plate that both can be read on.
struct DMGBackgroundView: View {
    static let size = CGSize(width: 660, height: 440)
    static let appIcon = CGPoint(x: 165, y: 190)
    static let applications = CGPoint(x: 495, y: 190)
    static let line = "Drag me to Applications.\nThen show me round."
    static let labelPlate = Color(red: 0.42, green: 0.50, blue: 0.62)

    /// Stand-ins for Finder's icons and names, to check the layout without mounting an image.
    var standIns: ColorScheme? = nil

    var body: some View {
        ZStack(alignment: .topLeading) {
            BlueprintBackground()
            // Where each icon goes: corner ticks round the icon and its name, as on a drawing, and the
            // plate the name sits on.
            ForEach([Self.appIcon, Self.applications], id: \.x) { centre in
                CornerTicks().stroke(Theme.chalkDim, lineWidth: 1.5)
                    .frame(width: 160, height: 196).position(x: centre.x, y: centre.y + 18)
                RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Self.labelPlate)
                    .frame(width: 150, height: 26).position(x: centre.x, y: centre.y + 83)
            }
            // The dimension arrow, app to Applications.
            DimensionArrow().stroke(Theme.chalk, style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
                .frame(width: 150, height: 14).position(x: 330, y: 244)
            Text("ONE DRAG").font(.system(size: 10, weight: .semibold, design: .monospaced)).kerning(1.5)
                .foregroundStyle(Theme.chalkDim).position(x: 330, y: 262)
            // Him, on the line, facing the way to go.
            SnailView(pixel: 4, animated: false).position(x: 330, y: 196)
            Rectangle().fill(Theme.chalkDim).frame(width: 110, height: 1.5).position(x: 330, y: 225)
            Text(Self.line)
                .font(Theme.body(12, weight: .medium)).foregroundStyle(Theme.ink).multilineTextAlignment(.center)
                .padding(.horizontal, 12).padding(.vertical, 8)
                .background(Theme.paper, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay(alignment: .bottom) {
                    Rectangle().fill(Theme.paper).frame(width: 10, height: 10).rotationEffect(.degrees(45)).offset(y: 4)
                }
                .position(x: 330, y: 128)
            Text("SNAG  ·  THE SNAG LIST FOR YOUR APP'S SCREENS  ·  THESNAG.APP")
                .font(.system(size: 9, weight: .medium, design: .monospaced)).kerning(1.2)
                .foregroundStyle(Theme.chalkDim).position(x: 330, y: 352)

            if let standIns {
                ForEach([("Snag.app", Self.appIcon, true), ("Applications", Self.applications, false)], id: \.0) { name, centre, isApp in
                    VStack(spacing: 4) {
                        Group {
                            if isApp { AppIconView().frame(width: 1024, height: 1024).scaleEffect(0.125).frame(width: 128, height: 128) }
                            else { Image(nsImage: NSWorkspace.shared.icon(forFile: "/Applications")).resizable().frame(width: 128, height: 128) }
                        }
                        Text(name).font(.system(size: 13)).foregroundStyle(standIns == .dark ? .white : .black)
                    }
                    .position(x: centre.x, y: centre.y + 17)
                }
            }
        }
        .frame(width: Self.size.width, height: Self.size.height)
        .environment(\.colorScheme, .dark)
    }
}

/// Four corner marks round a square.
private struct CornerTicks: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        let arm: CGFloat = 14
        for (x, dx) in [(rect.minX, arm), (rect.maxX, -arm)] {
            for (y, dy) in [(rect.minY, arm), (rect.maxY, -arm)] {
                path.move(to: CGPoint(x: x + dx, y: y)); path.addLine(to: CGPoint(x: x, y: y)); path.addLine(to: CGPoint(x: x, y: y + dy))
            }
        }
        return path
    }
}

/// A dashed line with a stop at its start and an arrowhead at its end.
private struct DimensionArrow: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        let y = rect.midY
        path.move(to: CGPoint(x: rect.minX, y: rect.minY)); path.addLine(to: CGPoint(x: rect.minX, y: rect.maxY))
        var x = rect.minX + 6
        while x < rect.maxX - 14 {
            path.move(to: CGPoint(x: x, y: y)); path.addLine(to: CGPoint(x: min(x + 8, rect.maxX - 10), y: y))
            x += 14
        }
        path.move(to: CGPoint(x: rect.maxX - 8, y: rect.minY)); path.addLine(to: CGPoint(x: rect.maxX, y: y))
        path.addLine(to: CGPoint(x: rect.maxX - 8, y: rect.maxY))
        return path
    }
}

enum DevDMGBackground {
    /// `--dmg-background-render out.png` writes the background at 1x and 2x;
    /// `--dmg-background-preview out.png` writes it with stand-in icons, light names over dark names.
    static func runIfAsked(_ arguments: [String]) -> Bool {
        for (name, preview) in [("--dmg-background-render", false), ("--dmg-background-preview", true)] {
            guard let flag = arguments.firstIndex(of: name), arguments.count > flag + 1 else { continue }
            let url = URL(fileURLWithPath: arguments[flag + 1])
            MainActor.assumeIsolated {
                if preview {
                    let both = VStack(spacing: 12) {
                        ForEach([ColorScheme.light, .dark], id: \.self) { scheme in
                            DMGBackgroundView(standIns: scheme).frame(width: 660, height: 400, alignment: .top).clipped()
                        }
                    }.padding(12).background(Color.gray)
                    write(both, scale: 2, to: url, points: nil)
                } else {
                    let base = url.deletingPathExtension()
                    let retina = base.deletingLastPathComponent().appendingPathComponent(base.lastPathComponent + "@2x.png")
                    write(DMGBackgroundView(), scale: 1, to: url, points: DMGBackgroundView.size)
                    write(DMGBackgroundView(), scale: 2, to: retina, points: DMGBackgroundView.size)
                }
            }
            return true
        }
        return false
    }

    @MainActor
    private static func write(_ view: some View, scale: CGFloat, to url: URL, points: CGSize?) {
        let renderer = ImageRenderer(content: view)
        renderer.scale = scale
        guard let image = renderer.cgImage else {
            FileHandle.standardError.write(Data("couldn't draw the disk image background\n".utf8))
            exit(1)
        }
        let rep = NSBitmapImageRep(cgImage: image)
        // 72 dpi at 1x and 144 at 2x, so both count as the same size in points.
        if let points { rep.size = points }
        try? rep.representation(using: .png, properties: [:])?.write(to: url)
    }
}
