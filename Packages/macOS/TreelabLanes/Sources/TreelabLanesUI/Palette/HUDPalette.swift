public import SwiftUI
public import TreelabTheme

/// The palette and shapes of the theme the person chose (``TreelabThemeCenter``), read by every
/// Treelab screen. Its colors come from a theme file only; the blue HUD (today's look) is the
/// default theme.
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
    /// Says which theme, mode and accent this is: views drawn outside SwiftUI are rebuilt when it changes.
    public let key: String

    /// The palette of a resolved theme.
    public init(_ resolved: ResolvedTheme) {
        self.init(palette: resolved.palette, shape: resolved.theme.shape, isDark: resolved.mode == .dark,
                  key: "\(resolved.theme.id)/\(resolved.mode.rawValue)/\(resolved.accentID ?? "")")
    }

    init(palette: ThemePalette, shape: ThemeShape, isDark: Bool, key: String) {
        background = Color(palette[.background])
        bar = Color(palette[.bar])
        card = Color(palette[.card])
        cardRaised = Color(palette[.cardRaised])
        buttonFill = Color(palette[.buttonFill])
        line = Color(palette[.line])
        lineBright = Color(palette[.lineBright])
        text = Color(palette[.text])
        textSecondary = Color(palette[.textSecondary])
        accent = Color(palette[.accent])
        onAccent = Color(palette[.onAccent])
        working = Color(palette[.working])
        waiting = Color(palette[.waiting])
        stopped = Color(palette[.stopped])
        error = Color(palette[.error])
        self.shape = shape
        self.isDark = isDark
        self.key = key
    }

    /// Only when no built-in theme file can be read (a damaged app): the Mac's own colors.
    static let emergency = HUDPalette(
        background: Color(nsColor: .windowBackgroundColor), bar: Color(nsColor: .underPageBackgroundColor),
        card: Color(nsColor: .controlBackgroundColor), cardRaised: Color(nsColor: .selectedContentBackgroundColor),
        buttonFill: Color(nsColor: .controlColor), line: Color(nsColor: .separatorColor), lineBright: Color(nsColor: .tertiaryLabelColor),
        text: Color(nsColor: .labelColor), textSecondary: Color(nsColor: .secondaryLabelColor), accent: Color(nsColor: .controlAccentColor),
        onAccent: Color(nsColor: .alternateSelectedControlTextColor), working: Color(nsColor: .controlAccentColor),
        waiting: Color(nsColor: .systemOrange), stopped: Color(nsColor: .secondaryLabelColor), error: Color(nsColor: .systemRed),
        shape: ThemeShape(cardCorner: 6, controlCorner: 5, controls: .rounded, primary: .outline, titles: .capitals, titleDesign: .standard),
        isDark: true, key: "emergency"
    )

    private init(background: Color, bar: Color, card: Color, cardRaised: Color, buttonFill: Color, line: Color, lineBright: Color,
                 text: Color, textSecondary: Color, accent: Color, onAccent: Color, working: Color, waiting: Color, stopped: Color,
                 error: Color, shape: ThemeShape, isDark: Bool, key: String) {
        self.background = background
        self.bar = bar
        self.card = card
        self.cardRaised = cardRaised
        self.buttonFill = buttonFill
        self.line = line
        self.lineBright = lineBright
        self.text = text
        self.textSecondary = textSecondary
        self.accent = accent
        self.onAccent = onAccent
        self.working = working
        self.waiting = waiting
        self.stopped = stopped
        self.error = error
        self.shape = shape
        self.isDark = isDark
        self.key = key
    }

    /// The palette of the theme chosen now.
    @MainActor public static var current: HUDPalette {
        TreelabThemeCenter.shared.palette
    }

    /// The color of one role of the theme.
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

    /// A corner radius drawn for the blue HUD at `hudRadius` points, scaled to this theme's cards
    /// (the blue HUD's cards have 6 points: its own radii are unchanged).
    public func radius(_ hudRadius: CGFloat) -> CGFloat {
        hudRadius * CGFloat(shape.cardCorner) / 6
    }

    /// The corner radius of buttons, fields and choices (a capsule for pill buttons).
    public var controlRadius: CGFloat {
        shape.controls == .pill ? 999 : CGFloat(shape.controlCorner)
    }

    /// The HUD's corner brackets and square panels (Ginkgo, the counter) belong to the themes whose
    /// cards are nearly square (6 points at most, the blue HUD's): on a round card a bracket would
    /// float off its curve, so round themes outline their panels instead.
    public var drawsCornerBrackets: Bool {
        shape.cardCorner <= 6
    }

    /// Radius of the HUD's framed panels (Ginkgo's): square with the brackets, the cards' radius otherwise.
    public var panelRadius: CGFloat {
        drawsCornerBrackets ? 0 : CGFloat(shape.cardCorner)
    }

    /// Radius of the buttons drawn on those panels: square with the brackets, the theme's buttons otherwise.
    public var panelControlRadius: CGFloat {
        drawsCornerBrackets ? 0 : controlRadius
    }

    /// A title font in this theme's design.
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
    /// The SwiftUI color of a theme color.
    init(_ color: ThemeColor) {
        self.init(.sRGB, red: Double(color.red) / 255, green: Double(color.green) / 255, blue: Double(color.blue) / 255, opacity: 1)
    }
}
