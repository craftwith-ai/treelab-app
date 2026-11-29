import CoreGraphics
import Testing
@testable import TreelabLanesUI

/// "Your style" shows the four built-in themes on one row of the welcome at both sizes of the
/// `Interface :` line. Seen 2026-11-29 at 1512×993: three cards, the fourth alone below, MODE
/// pushed under the bottom bar.
@Suite struct ThemePickerLayoutTests {
    /// Columns an adaptive grid makes in `width`: as many items of at least `minimum` as fit with their spacing.
    static func columns(width: CGFloat, minimum: CGFloat, spacing: CGFloat) -> Int {
        max(1, Int(((width + spacing) / (minimum + spacing)).rounded(.down)))
    }

    @Test("the four themes sit on one row of the welcome at 1280×800 and 1512×993", arguments: [CGFloat(1280), 1512])
    func fourCardsOnOneRow(window: CGFloat) {
        let size = AccountScreenSize(width: window)
        // The welcome's step column: the window less its left column, the divider and the steps' paddings.
        let content = window - size.leftColumn - 1 - 2 * size.padding
        let columns = Self.columns(width: content, minimum: ThemePicker.cardMinimum(size), spacing: size.cardSpacing)
        #expect(columns >= 4, "\(Int(window)) points: \(columns) columns in \(content) points")
    }
}
