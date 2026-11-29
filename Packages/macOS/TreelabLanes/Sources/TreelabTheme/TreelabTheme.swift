public import Foundation

/// One theme of Treelab, read from a theme file of format 1 (`.treelabtheme`): names, shapes,
/// one palette per mode it offers, and the accents a person may choose. Data only: no code, no
/// image, no font file, no link.
public struct TreelabTheme: Equatable, Sendable, Identifiable {
    /// The blue HUD's id: today's look, and the theme of whoever has not chosen one.
    public static let defaultID = "treelab.hud-bleu"
    /// The extension of a theme file.
    public static let fileExtension = "treelabtheme"

    /// A stable id (`treelab.hud-bleu`), lower case letters, digits, dots and dashes.
    public let id: String
    /// The name, by language.
    public let names: LocalizedNames
    /// One sentence that says what the theme looks like, by language.
    public let descriptions: LocalizedNames?
    /// The mode the theme is drawn for first.
    public let principalMode: ThemeMode
    /// Corners, buttons and titles.
    public let shape: ThemeShape
    /// One full palette per mode the theme offers.
    public let modes: [ThemeMode: ThemePalette]
    /// The accents a person may choose (empty: the palette's own accent).
    public let accents: [ThemeAccent]
    /// The accent used when none is chosen; set exactly when ``accents`` is not empty.
    public let defaultAccentID: String?

    /// The modes this theme offers, its principal mode first.
    public var offeredModes: [ThemeMode] {
        [principalMode] + ThemeMode.allCases.filter { $0 != principalMode && modes[$0] != nil }
    }

    /// The palette of `mode` with `accentID` applied: the accent replaces ``ThemeRole/accent``,
    /// ``ThemeRole/onAccent`` and ``ThemeRole/waiting`` (what waits for you wears the accent).
    /// - Parameters:
    ///   - mode: a mode the theme offers (another one gives its principal mode).
    ///   - accentID: an accent of the theme; `nil` or unknown gives its default accent.
    public func palette(mode: ThemeMode, accentID: String?) -> ThemePalette {
        let base = modes[mode] ?? modes[principalMode] ?? ThemePalette.empty
        guard let accent = accent(accentID), let colors = accent.colors[mode] ?? accent.colors[principalMode] else { return base }
        return base.replacing([.accent: colors.accent, .onAccent: colors.onAccent, .waiting: colors.accent])
    }

    /// The accent `id`, or the default one when `id` is `nil` or unknown; `nil` for a theme without accents.
    public func accent(_ id: String?) -> ThemeAccent? {
        accents.first { $0.id == id } ?? accents.first { $0.id == defaultAccentID }
    }
}

/// Dark or light.
public enum ThemeMode: String, CaseIterable, Sendable, Codable {
    case dark
    case light
}

/// The mode a person chooses: always light, always dark, or like the Mac.
public enum ThemeModeChoice: String, CaseIterable, Sendable, Codable {
    case light
    case dark
    case system
}

/// What each color of a palette is for.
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

/// A full palette: one color for every ``ThemeRole``.
public struct ThemePalette: Equatable, Sendable {
    static let empty = ThemePalette(colors: [:])

    private let colors: [ThemeRole: ThemeColor]

    init(colors: [ThemeRole: ThemeColor]) {
        self.colors = colors
    }

    /// The color of `role` (black if the palette was built incomplete, which the reader never does).
    public subscript(role: ThemeRole) -> ThemeColor {
        colors[role] ?? ThemeColor(red: 0, green: 0, blue: 0)
    }

    func replacing(_ changes: [ThemeRole: ThemeColor]) -> ThemePalette {
        ThemePalette(colors: colors.merging(changes) { _, new in new })
    }
}

/// Corners, buttons and titles of a theme.
public struct ThemeShape: Equatable, Sendable {
    /// Rounded buttons, or capsules.
    public enum Controls: String, Sendable, CaseIterable { case rounded, pill }
    /// The main button: an accent border on the button fill, or filled with the accent.
    public enum Primary: String, Sendable, CaseIterable { case outline, filled }
    /// Card titles in capitals, or as written.
    public enum Titles: String, Sendable, CaseIterable { case capitals, normal }
    /// How titles are drawn, with the Mac's own fonts.
    public enum TitleDesign: String, Sendable, CaseIterable { case standard, serif, rounded, monospaced }

    /// Corner radius of cards and panels, in points (0…24).
    public let cardCorner: Int
    /// Corner radius of buttons, fields and choices, in points (0…24).
    public let controlCorner: Int
    /// Rounded buttons or capsules.
    public let controls: Controls
    /// The main button's look.
    public let primary: Primary
    /// Card titles in capitals or not.
    public let titles: Titles
    /// The design of titles.
    public let titleDesign: TitleDesign

    /// Creates a shape.
    public init(cardCorner: Int, controlCorner: Int, controls: Controls, primary: Primary, titles: Titles, titleDesign: TitleDesign) {
        self.cardCorner = cardCorner
        self.controlCorner = controlCorner
        self.controls = controls
        self.primary = primary
        self.titles = titles
        self.titleDesign = titleDesign
    }
}

/// One accent of a theme, for each of its modes.
public struct ThemeAccent: Equatable, Sendable, Identifiable {
    /// The accent and the ink drawn on it, in one mode.
    public struct Colors: Equatable, Sendable {
        /// The accent.
        public let accent: ThemeColor
        /// The ink on an accent fill.
        public let onAccent: ThemeColor
    }

    /// A stable id (`vert-fluo`).
    public let id: String
    /// The name, by language.
    public let names: LocalizedNames
    /// The colors of the accent, for every mode of its theme.
    public let colors: [ThemeMode: Colors]
}

/// A text given in several languages, read with a fallback.
public struct LocalizedNames: Equatable, Sendable {
    /// The text of each language (`fr`, `pt-BR`, `zh-Hans`).
    public let values: [String: String]

    /// Creates names from their languages.
    public init(_ values: [String: String]) {
        self.values = values
    }

    /// The text for `language`: that language, then its base language (`fr-CA` → `fr`), then
    /// English, then the first language in alphabetical order.
    public func text(for language: String) -> String {
        if let exact = values[language] { return exact }
        if let base = language.split(separator: "-").first.map(String.init), let text = values[base] { return text }
        if let english = values["en"] { return english }
        return values.keys.sorted().first.flatMap { values[$0] } ?? ""
    }
}
