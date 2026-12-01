import AppKit
import SwiftUI
import Testing
@testable import TreelabLanesUI

/// Lot 16 risk: the old cyan meant both "chosen" and "at work". Dorée's accent also marks what waits
/// for you, so a lane at work must still be drawn in `working`, or the dot of a working lane and the
/// ring of a waiting one share one color (seen in review, 2026-11-29).
@MainActor
@Suite struct StatusGlyphTests {
    @Test(arguments: [true, false])
    func aWorkingLaneIsDrawnInTheWorkingColorNotTheAccent(isDark: Bool) throws {
        let colors = DoreePalette.colors(isDark: isDark)
        let working = try #require(colors[.working]), accent = try #require(colors[.accent])
        #expect(working != accent, "the test needs a palette whose accent is not its working color")
        let centre = try #require(Self.centrePixel(of: StatusGlyph(.working, size: 40, palette: .doree(isDark: isDark))))
        #expect(Self.near(centre, working), "centre \(centre), working \(working), accent \(accent)")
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
