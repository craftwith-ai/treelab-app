public import SwiftUI

/// The palette the lanes' indicators and banner read: Dorée (``DoreePalette``), dark or light like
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
}

extension Color {
    /// The SwiftUI color of a palette color.
    init(_ color: ThemeColor) {
        self.init(.sRGB, red: Double(color.red) / 255, green: Double(color.green) / 255, blue: Double(color.blue) / 255, opacity: 1)
    }
}
