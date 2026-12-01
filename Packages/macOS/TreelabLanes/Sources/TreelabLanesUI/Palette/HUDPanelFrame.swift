import SwiftUI

/// A framed panel in the theme's shapes: its fill, then a thin outline, or the HUD's corner
/// brackets where the theme draws them (``HUDPalette/drawsCornerBrackets``). A theme without
/// brackets outlines the whole panel in the brackets' color instead.
struct HUDPanelFrame: ViewModifier {
    let palette: HUDPalette
    let fill: Color?
    let stroke: Color
    let brackets: Bool
    let length: CGFloat
    let radius: CGFloat

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius)
        content
            .background { if let fill { shape.fill(fill) } }
            .overlay {
                if brackets && palette.drawsCornerBrackets {
                    HUDCorners(color: stroke, length: length)
                } else {
                    shape.stroke(stroke)
                }
            }
    }
}

extension View {
    /// Frames a panel in the theme's shapes.
    /// - Parameters:
    ///   - palette: the theme drawn.
    ///   - fill: the panel's background, or `nil`.
    ///   - stroke: the outline's color (the brackets' color when `brackets` is set).
    ///   - brackets: the HUD's corner brackets instead of an outline, where the theme draws them.
    ///   - length: the brackets' length.
    ///   - radius: the corner radius (default: ``HUDPalette/panelRadius``).
    func hudPanel(_ palette: HUDPalette, fill: Color? = nil, stroke: Color, brackets: Bool = false, length: CGFloat = 8,
                  radius: CGFloat? = nil) -> some View {
        modifier(HUDPanelFrame(palette: palette, fill: fill, stroke: stroke, brackets: brackets, length: length,
                               radius: radius ?? palette.panelRadius))
    }
}

/// The four corner brackets of a HUD card.
struct HUDCorners: View {
    let color: Color
    var length: CGFloat = 8

    var body: some View {
        GeometryReader { geometry in
            let w = geometry.size.width, h = geometry.size.height, l = length
            Path { path in
                path.move(to: CGPoint(x: 0, y: l)); path.addLine(to: .zero); path.addLine(to: CGPoint(x: l, y: 0))
                path.move(to: CGPoint(x: w - l, y: 0)); path.addLine(to: CGPoint(x: w, y: 0)); path.addLine(to: CGPoint(x: w, y: l))
                path.move(to: CGPoint(x: w, y: h - l)); path.addLine(to: CGPoint(x: w, y: h)); path.addLine(to: CGPoint(x: w - l, y: h))
                path.move(to: CGPoint(x: l, y: h)); path.addLine(to: CGPoint(x: 0, y: h)); path.addLine(to: CGPoint(x: 0, y: h - l))
            }
            .stroke(color, lineWidth: 1.5)
        }
        .allowsHitTesting(false)
    }
}
