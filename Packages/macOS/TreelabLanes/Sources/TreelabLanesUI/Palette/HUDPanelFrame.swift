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
