import AppKit
import SwiftUI
import Testing
import TreelabTheme
@testable import TreelabLanesUI

/// Lot 16 risk: the old cyan meant both "chosen" and "at work". Once a theme has its own accent
/// (which also marks what waits for you), a lane at work must still be drawn in `working`, or the
/// dot of a working lane and the ring of a waiting one share one color (seen in review, 2026-11-29).
@MainActor
@Suite struct StatusGlyphTests {
    @Test func aWorkingLaneIsDrawnInTheWorkingColorNotTheAccent() throws {
        let theme = try #require(ThemeLibrary.builtInThemes().first { $0.id == "treelab.hud-noir-blanc" })
        let resolved = try #require(ThemeResolver.resolve(ThemeChoice(themeID: theme.id, accentID: "vert-fluo", mode: .dark),
                                                          among: [theme], systemIsDark: true))
        let colors = resolved.palette
        #expect(colors[.working] != colors[.accent], "the test needs a theme whose accent is not its working color")
        let centre = try #require(Self.centrePixel(of: StatusGlyph(.working, size: 40, palette: HUDPalette(resolved))))
        #expect(Self.near(centre, colors[.working]), "centre \(centre), working \(colors[.working]), accent \(colors[.accent])")
    }

    /// The sRGB color at the middle of the rendered view.
    private static func centrePixel(of view: some View) -> ThemeColor? {
        let renderer = ImageRenderer(content: view)
        renderer.scale = 1
        guard let image = renderer.cgImage, let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        var bytes = [UInt8](repeating: 0, count: image.width * image.height * 4)
        guard let context = CGContext(data: &bytes, width: image.width, height: image.height, bitsPerComponent: 8,
                                      bytesPerRow: image.width * 4, space: space,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        let index = ((image.height / 2) * image.width + image.width / 2) * 4
        return ThemeColor(red: bytes[index], green: bytes[index + 1], blue: bytes[index + 2])
    }

    private static func near(_ a: ThemeColor, _ b: ThemeColor) -> Bool {
        abs(Int(a.red) - Int(b.red)) <= 3 && abs(Int(a.green) - Int(b.green)) <= 3 && abs(Int(a.blue) - Int(b.blue)) <= 3
    }
}
