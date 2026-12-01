/// What each color of the palette is for.
public enum ThemeRole: String, CaseIterable, Sendable {
    /// Window background.
    case background
    /// Sidebar and left column background.
    case bar
    /// Card background.
    case card
    /// Raised card, pressed button, chosen row.
    case cardRaised
    /// Button background.
    case buttonFill
    /// Thin separators (decorative).
    case line
    /// Field and button borders.
    case lineBright
    /// Text.
    case text
    /// Secondary text.
    case textSecondary
    /// Links, focus, the chosen option, the main button.
    case accent
    /// Ink drawn on an accent fill.
    case onAccent
    /// A lane at work.
    case working
    /// What waits for you.
    case waiting
    /// A stopped lane.
    case stopped
    /// Refusals and errors.
    case error
}

/// Corners, buttons and titles of the palette.
public struct ThemeShape: Equatable, Sendable {
    /// Rounded buttons, or capsules.
    public enum Controls: String, Sendable, CaseIterable { case rounded, pill }
    /// The main button: an accent border on the button fill, or filled with the accent.
    public enum Primary: String, Sendable, CaseIterable { case outline, filled }
    /// Card titles in capitals, or as written.
    public enum Titles: String, Sendable, CaseIterable { case capitals, normal }
    /// How titles are drawn, with the Mac's own fonts.
    public enum TitleDesign: String, Sendable, CaseIterable { case standard, serif, rounded, monospaced }

    /// Corner radius of cards and panels, in points.
    public let cardCorner: Int
    /// Corner radius of buttons, fields and choices, in points.
    public let controlCorner: Int
    /// Rounded buttons or capsules.
    public let controls: Controls
    /// The main button's look.
    public let primary: Primary
    /// Card titles in capitals or not.
    public let titles: Titles
    /// The design of titles.
    public let titleDesign: TitleDesign
}

/// Dorée, the engine's only palette since its themes left it (lane retrait-ecrans, lot 01): the
/// values of the former Dorée theme file, dark or light like the Mac.
enum DoreePalette {
    /// Round cards, capsule buttons, a filled main button, titles as written, rounded title font.
    static let shape = ThemeShape(cardCorner: 16, controlCorner: 12, controls: .pill, primary: .filled, titles: .normal,
                                  titleDesign: .rounded)

    /// The dark colors.
    static let dark: [ThemeRole: ThemeColor] = [
        .background: ThemeColor(0x141415), .bar: ThemeColor(0x1C1C1D), .card: ThemeColor(0x222223),
        .cardRaised: ThemeColor(0x383839), .buttonFill: ThemeColor(0x2D2D2E), .line: ThemeColor(0x414142),
        .lineBright: ThemeColor(0x818182), .text: ThemeColor(0xF5F6F7), .textSecondary: ThemeColor(0xAAB0B8),
        .accent: ThemeColor(0xF4BE7E), .onAccent: ThemeColor(0x141415), .working: ThemeColor(0x9EA3AB),
        .waiting: ThemeColor(0xF4BE7E), .stopped: ThemeColor(0x8A8D95), .error: ThemeColor(0xFF8F80),
    ]

    /// The light colors.
    static let light: [ThemeRole: ThemeColor] = [
        .background: ThemeColor(0xF5F5F6), .bar: ThemeColor(0xFBFBFC), .card: ThemeColor(0xFFFFFF),
        .cardRaised: ThemeColor(0xECECEF), .buttonFill: ThemeColor(0xF3F3F3), .line: ThemeColor(0xE7E7E7),
        .lineBright: ThemeColor(0x868688), .text: ThemeColor(0x1A1A1C), .textSecondary: ThemeColor(0x50535B),
        .accent: ThemeColor(0x8A5410), .onAccent: ThemeColor(0xFFFFFF), .working: ThemeColor(0x5F626B),
        .waiting: ThemeColor(0x8A5410), .stopped: ThemeColor(0x6E717A), .error: ThemeColor(0xB42318),
    ]

    /// The colors of `isDark`'s mode.
    static func colors(isDark: Bool) -> [ThemeRole: ThemeColor] {
        isDark ? dark : light
    }
}
