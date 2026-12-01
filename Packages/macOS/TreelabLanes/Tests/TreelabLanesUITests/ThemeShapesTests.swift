import AppKit
import SwiftUI
import Testing
@testable import TreelabLanesUI

/// Lot 16: Ginkgo and the counter drew the blue HUD's square frames and corner brackets in every
/// theme, the round "Dorée" included (seen on the screens, 2026-11-29). Dorée, the engine's only
/// palette now, draws its panels rounded and outlined all around, dark and light. Read from the
/// panel as it is drawn.
@MainActor
@Suite struct ThemeShapesTests {
    @Test("a panel's corner is rounded", arguments: [true, false])
    func panelCorner(isDark: Bool) throws {
        let palette = HUDPalette.doree(isDark: isDark)
        let panel = Color.clear.frame(width: 80, height: 48).hudPanel(palette, fill: palette.card, stroke: palette.line)
        let alpha = try #require(Self.alpha(of: panel, x: 1, y: 1))
        #expect(alpha == 0, "the corner is drawn square (alpha \(alpha))")
    }

    @Test("an outline all around, no corner brackets", arguments: [true, false])
    func outline(isDark: Bool) throws {
        let palette = HUDPalette.doree(isDark: isDark)
        #expect(!palette.drawsCornerBrackets)
        let panel = Color.clear.frame(width: 80, height: 48).hudPanel(palette, stroke: palette.lineBright, brackets: true)
        let middleOfTop = try #require(Self.alpha(of: panel, x: 40, y: 0))
        #expect(middleOfTop > 0, "HUD brackets on a round palette, the top edge is not outlined")
    }

    /// The opacity of the rendered view at a point (rendered at scale 2, so a 1-point line on the
    /// edge fully covers the edge's first pixel row).
    private static func alpha(of view: some View, x: Int, y: Int) -> UInt8? {
        let renderer = ImageRenderer(content: view)
        renderer.scale = 2
        guard let image = renderer.cgImage, let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        var bytes = [UInt8](repeating: 0, count: image.width * image.height * 4)
        guard let context = CGContext(data: &bytes, width: image.width, height: image.height, bitsPerComponent: 8,
                                      bytesPerRow: image.width * 4, space: space,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        let index = ((y * 2) * image.width + x * 2) * 4
        return bytes[index + 3]
    }
}
