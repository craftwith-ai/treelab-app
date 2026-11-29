import AppKit
import SwiftUI
import Testing
import TreelabTheme
@testable import TreelabLanesUI

/// Lot 16: Ginkgo and the counter drew the blue HUD's square frames and corner brackets in every
/// theme, the round "Douce" and "Dorée" included (seen on the screens, 2026-11-29). Square panels
/// and brackets belong to the themes whose cards are nearly square, the two HUDs; the others draw
/// their panels rounded and outlined all around. Read from the panel as it is drawn.
@MainActor
@Suite struct ThemeShapesTests {
    nonisolated static let ids = ["treelab.hud-bleu", "treelab.hud-noir-blanc", "treelab.douce", "treelab.doree"]
    static let hudThemes: Set<String> = ["treelab.hud-bleu", "treelab.hud-noir-blanc"]

    static func palette(_ id: String) throws -> HUDPalette {
        let theme = try #require(ThemeLibrary.builtInThemes().first { $0.id == id })
        let resolved = try #require(ThemeResolver.resolve(ThemeChoice(themeID: id, accentID: nil, mode: .system),
                                                          among: [theme], systemIsDark: true))
        return HUDPalette(resolved)
    }

    @Test("a panel's corner is square in the HUD themes, rounded in the others", arguments: ids)
    func panelCorner(id: String) throws {
        let palette = try Self.palette(id)
        let panel = Color.clear.frame(width: 80, height: 48).hudPanel(palette, fill: palette.card, stroke: palette.line)
        let alpha = try #require(Self.alpha(of: panel, x: 1, y: 1))
        if Self.hudThemes.contains(id) {
            #expect(alpha == 255, "\(id): the corner is not filled (alpha \(alpha))")
        } else {
            #expect(alpha == 0, "\(id): the corner is drawn square (alpha \(alpha))")
        }
    }

    @Test("corner brackets in the HUD themes, an outline all around in the others", arguments: ids)
    func brackets(id: String) throws {
        let palette = try Self.palette(id)
        let panel = Color.clear.frame(width: 80, height: 48).hudPanel(palette, stroke: palette.lineBright, brackets: true)
        let middleOfTop = try #require(Self.alpha(of: panel, x: 40, y: 0))
        if Self.hudThemes.contains(id) {
            #expect(middleOfTop == 0, "\(id): the top edge is outlined between the brackets (alpha \(middleOfTop))")
        } else {
            #expect(middleOfTop > 0, "\(id): HUD brackets on a round theme, the top edge is not outlined")
        }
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
