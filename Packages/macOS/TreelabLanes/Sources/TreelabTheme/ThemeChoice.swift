public import Foundation

/// What a person chose: a theme, its accent and the mode.
public struct ThemeChoice: Codable, Equatable, Sendable {
    /// The theme's id.
    public var themeID: String
    /// The accent's id, `nil` for the theme's default accent.
    public var accentID: String?
    /// Light, dark or like the Mac.
    public var mode: ThemeModeChoice

    /// The choice of whoever has not chosen: the blue HUD, like the Mac (it is dark only).
    public static let standard = ThemeChoice(themeID: TreelabTheme.defaultID, accentID: nil, mode: .system)

    /// Creates a choice.
    public init(themeID: String, accentID: String?, mode: ThemeModeChoice) {
        self.themeID = themeID
        self.accentID = accentID
        self.mode = mode
    }
}

/// The theme to draw: the theme found for a choice, its mode, its accent and its palette.
public struct ResolvedTheme: Equatable, Sendable {
    /// The theme.
    public let theme: TreelabTheme
    /// The mode drawn.
    public let mode: ThemeMode
    /// The accent applied, `nil` for a theme without accents.
    public let accentID: String?
    /// The colors, accent applied.
    public let palette: ThemePalette
    /// `true` when the chosen theme was not found and the blue HUD stands in.
    public let fellBack: Bool
}

/// Turns a choice into the theme to draw.
public enum ThemeResolver {
    /// Resolves `choice` among `themes`.
    /// - Parameters:
    ///   - choice: the saved choice, `nil` when none.
    ///   - themes: the themes available (built-in first).
    ///   - systemIsDark: the Mac's appearance, for ``ThemeModeChoice/system``.
    /// - Returns: the chosen theme, or the blue HUD (``ResolvedTheme/fellBack`` when a chosen theme is
    ///   missing); `nil` only when `themes` is empty.
    public static func resolve(_ choice: ThemeChoice?, among themes: [TreelabTheme], systemIsDark: Bool) -> ResolvedTheme? {
        let wanted = choice ?? .standard
        let found = themes.first { $0.id == wanted.themeID }
        guard let theme = found ?? themes.first(where: { $0.id == TreelabTheme.defaultID }) ?? themes.first else { return nil }
        let asked: ThemeMode = switch wanted.mode {
        case .light: .light
        case .dark: .dark
        case .system: systemIsDark ? .dark : .light
        }
        let mode = theme.modes[asked] != nil ? asked : theme.principalMode
        let accentID = found == nil ? nil : wanted.accentID
        let accent = theme.accent(accentID)
        return ResolvedTheme(theme: theme, mode: mode, accentID: accent?.id,
                             palette: theme.palette(mode: mode, accentID: accent?.id), fellBack: found == nil)
    }
}

/// Saves and reads the choice in the preferences (`TreelabTheme`).
public struct ThemeChoiceStore {
    /// The preference key.
    public static let key = "TreelabTheme"

    private let defaults: UserDefaults

    /// Creates a store over `defaults`.
    public init(defaults: UserDefaults) {
        self.defaults = defaults
    }

    /// The saved choice; `nil` when none or damaged.
    public func load() -> ThemeChoice? {
        defaults.data(forKey: Self.key).flatMap { try? JSONDecoder().decode(ThemeChoice.self, from: $0) }
    }

    /// Saves `choice`.
    public func save(_ choice: ThemeChoice) {
        if let data = try? JSONEncoder().encode(choice) { defaults.set(data, forKey: Self.key) }
    }
}
