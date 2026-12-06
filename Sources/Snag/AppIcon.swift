import AppKit
import SwiftUI

/// The app icon: the snail on a blueprint tile, a red sticker in the corner. Drawn in code so it can
/// be rebuilt at any size; `Snag --icon-render out.png` writes the 1024-point master.
struct AppIconView: View {
    var body: some View {
        ZStack {
            BlueprintBackground()
            SnailView(pixel: 28)
                .offset(x: 6, y: 34)
            Sticker(number: 1, colour: Theme.major, size: 190)
                .offset(x: 236, y: -236)
        }
        .frame(width: 824, height: 824)
        .clipShape(RoundedRectangle(cornerRadius: 185, style: .continuous))
        .shadow(color: .black.opacity(0.3), radius: 18, y: 10)
        .frame(width: 1024, height: 1024)
    }
}

enum DevIcon {
    static func runIfAsked(_ arguments: [String]) -> Bool {
        guard let flag = arguments.firstIndex(of: "--icon-render"), arguments.count > flag + 1 else { return false }
        let output = arguments[flag + 1]
        MainActor.assumeIsolated {
            let renderer = ImageRenderer(content: AppIconView().environment(\.colorScheme, .dark))
            renderer.scale = 1
            guard let image = renderer.nsImage, let tiff = image.tiffRepresentation,
                  let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) else {
                FileHandle.standardError.write(Data("icon render failed\n".utf8))
                exit(1)
            }
            try? png.write(to: URL(fileURLWithPath: output))
        }
        return true
    }
}
