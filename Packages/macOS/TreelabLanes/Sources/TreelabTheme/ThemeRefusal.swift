public import Foundation

/// Why a theme file is refused. The interface turns each case into plain words.
public enum ThemeRefusal: Error, Equatable, Sendable {
    /// The file cannot be read (missing, a folder, no permission).
    case unreadable
    /// The file is larger than ``ThemeReader/maximumBytes``.
    case tooLarge(bytes: Int)
    /// The file is not a JSON object.
    case notJSON
    /// `format` is not 1.
    case unsupportedFormat
    /// A key this format does not know, at its dotted path (`modes.dark.shadow`).
    case unknownKey(String)
    /// A required key is absent, at its dotted path.
    case missingKey(String)
    /// A value of the wrong kind or outside its range, at its dotted path.
    case invalidValue(String)
    /// A color too faint on a surface.
    case lowContrast(ThemeContrastProblem)
    /// The id is a built-in theme's.
    case sameIDAsBuiltIn(String)
    /// No installed theme has this id (built-in themes cannot be removed).
    case notInstalled(String)
}

/// One pair of colors under its contrast threshold.
public struct ThemeContrastProblem: Equatable, Sendable {
    /// The mode of the palette.
    public let mode: ThemeMode
    /// The accent applied, if the theme has accents.
    public let accentID: String?
    /// The color drawn.
    public let foreground: ThemeRole
    /// The surface it is drawn on.
    public let background: ThemeRole
    /// The measured ratio.
    public let ratio: Double
    /// The ratio needed (4.5 for text, 3 for states and borders).
    public let needed: Double
}
