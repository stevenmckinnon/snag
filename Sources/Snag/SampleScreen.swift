import AppKit
import SwiftUI
import SnagCore

/// The screen he brings along on a first visit: a made-up plant app with four faults drawn in on
/// purpose, so a new owner sees what he does before giving him anything. No Claude Code call is made.
enum SampleScreen {
    static let size = CGSize(width: 390, height: 844)
    static let screen = "iPhone, a sample plant app"

    static var file: URL {
        AppFolders.support.appendingPathComponent("sample", isDirectory: true).appendingPathComponent("Sample screen.png")
    }

    static func isSample(_ room: Room) -> Bool { room.imagePath == file.path }

    /// What he finds, most noticeable first. The regions match where `SampleScreenView` draws each fault.
    static var snags: [Snag] {
        [
            Snag(title: "Red button for an everyday action",
                 detail: "\"Water all\" is red, which reads as delete or danger. Nothing here is destructive.",
                 severity: .major, box: region(x: 20, y: 640, w: 350, h: 52)),
            Snag(title: "Third card taller than its row",
                 detail: "Fern is taller than Monstera and Basil, so the row has a ragged bottom edge.",
                 severity: .minor, box: region(x: 260, y: 150, w: 110, h: 176)),
            Snag(title: "Title and subtitle on two margins",
                 detail: "\"Your plants\" starts at the page margin; the line under it is indented further.",
                 severity: .minor, box: region(x: 14, y: 60, w: 250, h: 76)),
            Snag(title: "Uneven gap before the last row",
                 detail: "The first two rows sit close together; the third has more than twice the gap above it.",
                 severity: .minor, box: region(x: 20, y: 512, w: 350, h: 36)),
        ]
    }

    private static func region(x: CGFloat, y: CGFloat, w: CGFloat, h: CGFloat) -> Box {
        Box(x: x / size.width, y: y / size.height, w: w / size.width, h: h / size.height)
    }

    /// Draws the sample to its file and returns the path.
    @MainActor
    static func write(to url: URL = file) throws -> String {
        let renderer = ImageRenderer(content: SampleScreenView().environment(\.colorScheme, .light))
        renderer.scale = 2
        guard let image = renderer.nsImage, let tiff = image.tiffRepresentation,
              let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) else {
            throw CocoaError(.fileWriteUnknown)
        }
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try png.write(to: url, options: .atomic)
        return url.path
    }
}

/// The made-up app. Everything is placed by hand so the faults are exactly where the snags say.
struct SampleScreenView: View {
    private let plants: [(name: String, due: String, colour: Color, height: CGFloat)] = [
        ("Monstera", "Water today", Theme.sampleLeaf, 150),
        ("Basil", "Water today", Theme.sampleSprout, 150),
        ("Fern", "In 2 days", Theme.sampleMoss, 176),
    ]
    private let jobs: [(title: String, detail: String, y: CGFloat)] = [
        ("Water the monstera", "Kitchen window", 392),
        ("Water the basil", "Balcony", 462),
        ("Turn the fern", "Hallway", 548),
    ]

    var body: some View {
        ZStack(alignment: .topLeading) {
            Theme.sampleBackground
            Text("9:41").font(.system(size: 16, weight: .semibold)).foregroundStyle(Theme.sampleInk).offset(x: 28, y: 18)
            Text("Your plants").font(.system(size: 34, weight: .bold)).foregroundStyle(Theme.sampleInk).offset(x: 20, y: 62)
            // Fault: indented further than the title above it.
            Text("3 need water today").font(.system(size: 15)).foregroundStyle(Theme.sampleInkDim).offset(x: 34, y: 108)

            ForEach(Array(plants.enumerated()), id: \.offset) { index, plant in
                // Fault: the third card is taller.
                VStack(alignment: .leading, spacing: 6) {
                    RoundedRectangle(cornerRadius: 10, style: .continuous).fill(plant.colour)
                        .frame(height: plant.height - 70)
                        .overlay(Image(systemName: "leaf.fill").font(.system(size: 24)).foregroundStyle(.white.opacity(0.85)))
                    Text(plant.name).font(.system(size: 14, weight: .semibold)).foregroundStyle(Theme.sampleInk)
                    Text(plant.due).font(.system(size: 11)).foregroundStyle(Theme.sampleInkDim)
                }
                .padding(8)
                .frame(width: 110, height: plant.height, alignment: .top)
                .background(Theme.sampleCard, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                .offset(x: 20 + CGFloat(index) * 120, y: 150)
            }

            Text("Today").font(.system(size: 20, weight: .semibold)).foregroundStyle(Theme.sampleInk).offset(x: 20, y: 352)
            ForEach(Array(jobs.enumerated()), id: \.offset) { _, job in
                // Fault: the last row sits further down than the rhythm of the first two.
                HStack(spacing: 12) {
                    Image(systemName: "drop.fill").foregroundStyle(Theme.sampleLeaf).frame(width: 28)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(job.title).font(.system(size: 15, weight: .medium)).foregroundStyle(Theme.sampleInk)
                        Text(job.detail).font(.system(size: 12)).foregroundStyle(Theme.sampleInkDim)
                    }
                    Spacer()
                    Image(systemName: "circle").foregroundStyle(Theme.sampleInkDim)
                }
                .padding(.horizontal, 14)
                .frame(width: 350, height: 60)
                .background(Theme.sampleCard, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                .offset(x: 20, y: job.y)
            }

            // Fault: red, for something that isn't destructive.
            Text("Water all").font(.system(size: 17, weight: .semibold)).foregroundStyle(.white)
                .frame(width: 350, height: 52)
                .background(Theme.major, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                .offset(x: 20, y: 640)

            HStack(spacing: 0) {
                ForEach(["leaf.fill", "calendar", "bell", "person"], id: \.self) { icon in
                    Image(systemName: icon).font(.system(size: 20))
                        .foregroundStyle(icon == "leaf.fill" ? Theme.sampleLeaf : Theme.sampleInkDim)
                        .frame(maxWidth: .infinity)
                }
            }
            .frame(width: SampleScreen.size.width, height: 84, alignment: .top)
            .padding(.top, 14)
            .background(Theme.sampleCard)
            .offset(y: 760)
        }
        .frame(width: SampleScreen.size.width, height: SampleScreen.size.height, alignment: .topLeading)
        .clipped()
    }
}

/// `Snag --sample-render out.png` draws the sample screen on its own.
enum DevSample {
    static func runIfAsked(_ arguments: [String]) -> Bool {
        guard let flag = arguments.firstIndex(of: "--sample-render"), arguments.count > flag + 1 else { return false }
        let output = URL(fileURLWithPath: arguments[flag + 1])
        MainActor.assumeIsolated {
            do { _ = try SampleScreen.write(to: output) }
            catch { FileHandle.standardError.write(Data("sample render failed\n".utf8)); exit(1) }
        }
        return true
    }
}
