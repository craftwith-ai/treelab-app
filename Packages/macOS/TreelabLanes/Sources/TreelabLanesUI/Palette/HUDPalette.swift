public import SwiftUI

/// The palette and shapes every Treelab screen reads: Dorée (``DoreePalette``), dark or light like
/// the Mac (``TreelabPaletteCenter``).
public struct HUDPalette: Sendable {
    /// Window background.
    public let background: Color
    /// Sidebar and left column background.
    public let bar: Color
    /// Card background.
    public let card: Color
    /// Raised card, pressed button, chosen row.
    public let cardRaised: Color
    /// Button background.
    public let buttonFill: Color
    /// Thin line.
    public let line: Color
    /// Bright line, field and button borders.
    public let lineBright: Color
    /// Text.
    public let text: Color
    /// Secondary text.
    public let textSecondary: Color
    /// Links, focus, the chosen option, the main button.
    public let accent: Color
    /// Ink on an accent fill.
    public let onAccent: Color
    /// A lane at work.
    public let working: Color
    /// What waits for you.
    public let waiting: Color
    /// Stopped.
    public let stopped: Color
    /// Refusals and errors.
    public let error: Color
    /// Corners, buttons and titles.
    public let shape: ThemeShape
    /// `true` for a dark palette.
    public let isDark: Bool
    /// Says which mode this is: views drawn outside SwiftUI are rebuilt when it changes.
    public let key: String

    /// Dorée, dark or light.
    /// - Parameter isDark: `true` for the dark colors.
    public static func doree(isDark: Bool) -> HUDPalette {
        HUDPalette(colors: DoreePalette.colors(isDark: isDark), shape: DoreePalette.shape, isDark: isDark,
                   key: isDark ? "doree/dark" : "doree/light")
    }

    init(colors: [ThemeRole: ThemeColor], shape: ThemeShape, isDark: Bool, key: String) {
        func color(_ role: ThemeRole) -> Color { Color(colors[role] ?? ThemeColor(red: 0, green: 0, blue: 0)) }
        background = color(.background)
        bar = color(.bar)
        card = color(.card)
        cardRaised = color(.cardRaised)
        buttonFill = color(.buttonFill)
        line = color(.line)
        lineBright = color(.lineBright)
        text = color(.text)
        textSecondary = color(.textSecondary)
        accent = color(.accent)
        onAccent = color(.onAccent)
        working = color(.working)
        waiting = color(.waiting)
        stopped = color(.stopped)
        error = color(.error)
        self.shape = shape
        self.isDark = isDark
        self.key = key
    }

    /// The palette drawn now (Dorée, in the Mac's mode).
    @MainActor public static var current: HUDPalette {
        TreelabPaletteCenter.shared.palette
    }

    /// The color of one role.
    public func color(_ role: ThemeRole) -> Color {
        switch role {
        case .background: background
        case .bar: bar
        case .card: card
        case .cardRaised: cardRaised
        case .buttonFill: buttonFill
        case .line: line
        case .lineBright: lineBright
        case .text: text
        case .textSecondary: textSecondary
        case .accent: accent
        case .onAccent: onAccent
        case .working: working
        case .waiting: waiting
        case .stopped: stopped
        case .error: error
        }
    }

    /// Light or dark, for the system controls drawn inside Treelab's screens.
    public var colorScheme: ColorScheme {
        isDark ? .dark : .light
    }

    /// A corner radius drawn for the blue HUD at `hudRadius` points, scaled to the palette's cards
    /// (the blue HUD's cards have 6 points: its own radii are unchanged).
    public func radius(_ hudRadius: CGFloat) -> CGFloat {
        hudRadius * CGFloat(shape.cardCorner) / 6
    }

    /// The corner radius of buttons, fields and choices (a capsule for pill buttons).
    public var controlRadius: CGFloat {
        shape.controls == .pill ? 999 : CGFloat(shape.controlCorner)
    }

    /// The HUD's corner brackets and square panels (Ginkgo, the counter) belong to palettes whose
    /// cards are nearly square (6 points at most, the blue HUD's): on a round card a bracket would
    /// float off its curve, so a round palette such as Dorée outlines its panels instead.
    public var drawsCornerBrackets: Bool {
        shape.cardCorner <= 6
    }

    /// Radius of the HUD's framed panels (Ginkgo's): square with the brackets, the cards' radius otherwise.
    public var panelRadius: CGFloat {
        drawsCornerBrackets ? 0 : CGFloat(shape.cardCorner)
    }

    /// Radius of the buttons drawn on those panels: square with the brackets, the palette's buttons otherwise.
    public var panelControlRadius: CGFloat {
        drawsCornerBrackets ? 0 : controlRadius
    }

    /// A title font in the palette's design.
    public func titleFont(size: CGFloat, weight: Font.Weight) -> Font {
        let design: Font.Design = switch shape.titleDesign {
        case .standard: .default
        case .serif: .serif
        case .rounded: .rounded
        case .monospaced: .monospaced
        }
        return .system(size: size, weight: weight, design: design)
    }
}

extension Color {
    /// The SwiftUI color of a palette color.
    init(_ color: ThemeColor) {
        self.init(.sRGB, red: Double(color.red) / 255, green: Double(color.green) / 255, blue: Double(color.blue) / 255, opacity: 1)
    }
}
