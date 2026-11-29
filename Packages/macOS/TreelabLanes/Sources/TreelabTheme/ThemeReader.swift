public import Foundation

/// Reads and checks a theme file of format 1. Strict: an unknown key, a missing key, a value
/// out of range or a color too faint refuses the whole file. Nothing in a file is executed,
/// opened or loaded: it holds only names, numbers, a few words and `#RRGGBB` colors.
public enum ThemeReader {
    /// The largest file accepted, checked before parsing.
    public static let maximumBytes = 65_536

    /// The contrast rules, checked for every mode and every accent.
    static let rules: [(foreground: [ThemeRole], on: [ThemeRole], needed: Double)] = [
        ([.text], [.background, .bar, .card, .cardRaised, .buttonFill], 4.5),
        ([.textSecondary], [.background, .bar, .card, .cardRaised, .buttonFill], 4.5),
        ([.onAccent], [.accent], 4.5),
        ([.accent, .working, .waiting, .stopped, .error, .lineBright], [.background, .bar, .card, .cardRaised, .buttonFill], 3),
    ]


    /// Reads a theme file.
    /// - Parameter data: the file's bytes.
    /// - Returns: the theme, every rule checked.
    /// - Throws: ``ThemeRefusal``, the first problem found.
    public static func read(_ data: Data) throws -> TreelabTheme {
        guard data.count <= maximumBytes else { throw ThemeRefusal.tooLarge(bytes: data.count) }
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { throw ThemeRefusal.notJSON }
        guard let format = root["format"] as? NSNumber, !isBool(format), format == 1 else {
            throw root["format"] == nil ? ThemeRefusal.missingKey("format") : ThemeRefusal.unsupportedFormat
        }
        try onlyKeys(root, ["format", "id", "name", "description", "principalMode", "shape", "modes", "accents", "defaultAccent"],
                     required: ["format", "id", "name", "principalMode", "shape", "modes"], at: "")
        let id = try identifier(root["id"], at: "id")
        let names = try localized(root["name"], at: "name", longest: 40)
        let descriptions = try root["description"].map { try localized($0, at: "description", longest: 160) }
        let modes = try palettes(root["modes"])
        guard let principal = (root["principalMode"] as? String).flatMap(ThemeMode.init(rawValue:)), modes[principal] != nil else {
            throw ThemeRefusal.invalidValue("principalMode")
        }
        let shape = try readShape(root["shape"])
        let accents = try readAccents(root["accents"], modes: Set(modes.keys))
        let defaultAccent: String?
        switch (accents.isEmpty, root["defaultAccent"]) {
        case (true, nil): defaultAccent = nil
        case (true, .some): throw ThemeRefusal.unknownKey("defaultAccent")
        case (false, nil): throw ThemeRefusal.missingKey("defaultAccent")
        case let (false, .some(value)):
            guard let text = value as? String, accents.contains(where: { $0.id == text }) else { throw ThemeRefusal.invalidValue("defaultAccent") }
            defaultAccent = text
        }
        let theme = TreelabTheme(id: id, names: names, descriptions: descriptions, principalMode: principal, shape: shape,
                                 modes: modes, accents: accents, defaultAccentID: defaultAccent)
        if let problem = contrastProblems(of: theme).first { throw ThemeRefusal.lowContrast(problem) }
        return theme
    }

    /// Every pair under its threshold, for every mode and every accent (none for a readable theme).
    public static func contrastProblems(of theme: TreelabTheme) -> [ThemeContrastProblem] {
        let accentIDs: [String?] = theme.accents.isEmpty ? [nil] : theme.accents.map(\.id)
        var problems: [ThemeContrastProblem] = []
        for mode in ThemeMode.allCases where theme.modes[mode] != nil {
            for accentID in accentIDs {
                let palette = theme.palette(mode: mode, accentID: accentID)
                for rule in rules {
                    for foreground in rule.foreground {
                        for surface in rule.on {
                            let ratio = ThemeColor.contrast(palette[foreground], palette[surface])
                            if ratio < rule.needed {
                                problems.append(ThemeContrastProblem(mode: mode, accentID: accentID, foreground: foreground,
                                                                     background: surface, ratio: ratio, needed: rule.needed))
                            }
                        }
                    }
                }
            }
        }
        return problems
    }

    // MARK: Parts

    private static func palettes(_ value: Any?) throws -> [ThemeMode: ThemePalette] {
        guard let object = value as? [String: Any], !object.isEmpty else { throw ThemeRefusal.invalidValue("modes") }
        try onlyKeys(object, ThemeMode.allCases.map(\.rawValue), required: [], at: "modes")
        var modes: [ThemeMode: ThemePalette] = [:]
        for mode in ThemeMode.allCases {
            guard let raw = object[mode.rawValue] else { continue }
            let path = "modes.\(mode.rawValue)"
            guard let colors = raw as? [String: Any] else { throw ThemeRefusal.invalidValue(path) }
            let roles = ThemeRole.allCases.map(\.rawValue)
            try onlyKeys(colors, roles, required: roles, at: path)
            var palette: [ThemeRole: ThemeColor] = [:]
            for role in ThemeRole.allCases {
                palette[role] = try color(colors[role.rawValue], at: "\(path).\(role.rawValue)")
            }
            modes[mode] = ThemePalette(colors: palette)
        }
        return modes
    }

    private static func readShape(_ value: Any?) throws -> ThemeShape {
        guard let object = value as? [String: Any] else { throw ThemeRefusal.invalidValue("shape") }
        let keys = ["cardCorner", "controlCorner", "controls", "primary", "titles", "titleDesign"]
        try onlyKeys(object, keys, required: keys, at: "shape")
        return ThemeShape(
            cardCorner: try corner(object["cardCorner"], at: "shape.cardCorner"),
            controlCorner: try corner(object["controlCorner"], at: "shape.controlCorner"),
            controls: try word(object["controls"], at: "shape.controls"),
            primary: try word(object["primary"], at: "shape.primary"),
            titles: try word(object["titles"], at: "shape.titles"),
            titleDesign: try word(object["titleDesign"], at: "shape.titleDesign")
        )
    }

    private static func readAccents(_ value: Any?, modes: Set<ThemeMode>) throws -> [ThemeAccent] {
        guard let value else { return [] }
        guard let list = value as? [Any], (1...8).contains(list.count) else { throw ThemeRefusal.invalidValue("accents") }
        var accents: [ThemeAccent] = []
        for (index, item) in list.enumerated() {
            let path = "accents.\(index)"
            guard let object = item as? [String: Any] else { throw ThemeRefusal.invalidValue(path) }
            let modeKeys = modes.map(\.rawValue).sorted()
            try onlyKeys(object, ["id", "name"] + modeKeys, required: ["id", "name"] + modeKeys, at: path)
            let id = try identifier(object["id"], at: "\(path).id")
            guard !accents.contains(where: { $0.id == id }) else { throw ThemeRefusal.invalidValue("\(path).id") }
            var colors: [ThemeMode: ThemeAccent.Colors] = [:]
            for mode in modes {
                let modePath = "\(path).\(mode.rawValue)"
                guard let pair = object[mode.rawValue] as? [String: Any] else { throw ThemeRefusal.invalidValue(modePath) }
                try onlyKeys(pair, ["accent", "onAccent"], required: ["accent", "onAccent"], at: modePath)
                colors[mode] = ThemeAccent.Colors(accent: try color(pair["accent"], at: "\(modePath).accent"),
                                                  onAccent: try color(pair["onAccent"], at: "\(modePath).onAccent"))
            }
            accents.append(ThemeAccent(id: id, names: try localized(object["name"], at: "\(path).name", longest: 40), colors: colors))
        }
        return accents
    }

    // MARK: Values

    private static func onlyKeys(_ object: [String: Any], _ allowed: [String], required: [String], at path: String) throws {
        let prefix = path.isEmpty ? "" : "\(path)."
        if let unknown = object.keys.sorted().first(where: { !allowed.contains($0) }) { throw ThemeRefusal.unknownKey(prefix + unknown) }
        if let missing = required.first(where: { object[$0] == nil }) { throw ThemeRefusal.missingKey(prefix + missing) }
    }

    private static func identifier(_ value: Any?, at path: String) throws -> String {
        guard let text = value as? String, (3...64).contains(text.count), isIdentifier(text) else {
            throw ThemeRefusal.invalidValue(path)
        }
        return text
    }

    private static func localized(_ value: Any?, at path: String, longest: Int) throws -> LocalizedNames {
        guard let object = value as? [String: Any], !object.isEmpty else { throw ThemeRefusal.invalidValue(path) }
        var values: [String: String] = [:]
        for (language, text) in object {
            guard isLanguage(language),
                  let text = text as? String, (1...longest).contains(text.count),
                  !text.contains(where: { $0.isNewline }) else { throw ThemeRefusal.invalidValue("\(path).\(language)") }
            values[language] = text
        }
        return LocalizedNames(values)
    }

    private static func color(_ value: Any?, at path: String) throws -> ThemeColor {
        guard let text = value as? String, let color = ThemeColor(hex: text) else { throw ThemeRefusal.invalidValue(path) }
        return color
    }

    private static func corner(_ value: Any?, at path: String) throws -> Int {
        guard let number = value as? NSNumber, !isBool(number), number.doubleValue == number.doubleValue.rounded(),
              (0...24).contains(number.intValue) else { throw ThemeRefusal.invalidValue(path) }
        return number.intValue
    }

    private static func word<Word: RawRepresentable<String>>(_ value: Any?, at path: String) throws -> Word {
        guard let text = value as? String, let word = Word(rawValue: text) else { throw ThemeRefusal.invalidValue(path) }
        return word
    }

    /// Lower case letters and digits, in parts joined by single dots or dashes (`treelab.hud-bleu`).
    static func isIdentifier(_ text: String) -> Bool {
        let parts = text.split(separator: "-", omittingEmptySubsequences: false)
            .flatMap { $0.split(separator: ".", omittingEmptySubsequences: false) }
        return parts.allSatisfy { part in
            !part.isEmpty && part.unicodeScalars.allSatisfy { ("a"..."z").contains($0) || ("0"..."9").contains($0) }
        }
    }

    /// A language tag: 2 or 3 lower case letters, then parts of 2 to 8 letters or digits (`pt-BR`, `zh-Hans`).
    static func isLanguage(_ text: String) -> Bool {
        let parts = text.split(separator: "-", omittingEmptySubsequences: false)
        guard let first = parts.first, (2...3).contains(first.count),
              first.unicodeScalars.allSatisfy({ ("a"..."z").contains($0) }) else { return false }
        return parts.dropFirst().allSatisfy { part in
            (2...8).contains(part.count) && part.unicodeScalars.allSatisfy { $0.properties.isASCIIHexDigit || ("a"..."z").contains($0) || ("A"..."Z").contains($0) }
        }
    }

    private static func isBool(_ number: NSNumber) -> Bool {
        CFGetTypeID(number) == CFBooleanGetTypeID()
    }
}
