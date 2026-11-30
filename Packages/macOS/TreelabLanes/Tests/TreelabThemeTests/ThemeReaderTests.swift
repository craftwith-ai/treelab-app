import Foundation
import Testing
@testable import TreelabTheme

@Suite("Theme file reader (format 1)")
struct ThemeReaderTests {
    @Test("a valid file is read with its roles, shape, modes and accents")
    func readsValidFile() throws {
        let theme = try ThemeReader.read(data(sampleTheme()))
        #expect(theme.id == "exemple.nuit")
        #expect(theme.principalMode == .dark)
        #expect(theme.offeredModes == [.dark, .light])
        #expect(theme.shape == ThemeShape(cardCorner: 6, controlCorner: 5, controls: .rounded, primary: .outline,
                                          titles: .capitals, titleDesign: .standard))
        #expect(theme.accents.map(\.id) == ["vert", "rose"])
        #expect(theme.defaultAccentID == "vert")
        #expect(theme.modes[.dark]?[.text] == ThemeColor(hex: "#F2F2F2"))
    }

    @Test("not JSON is refused")
    func refusesNotJSON() {
        #expect(throws: ThemeRefusal.notJSON) { try ThemeReader.read(Data("pas du json".utf8)) }
        #expect(throws: ThemeRefusal.notJSON) { try ThemeReader.read(Data("[1, 2]".utf8)) }
    }

    @Test("a file over 64 KiB is refused before it is parsed")
    func refusesLargeFile() {
        let big = Data(repeating: 0x20, count: ThemeReader.maximumBytes + 1)
        #expect(throws: ThemeRefusal.tooLarge(bytes: ThemeReader.maximumBytes + 1)) { try ThemeReader.read(big) }
    }

    @Test("another format number is refused")
    func refusesOtherFormat() {
        #expect(throws: ThemeRefusal.unsupportedFormat) { try ThemeReader.read(data(changed(sampleTheme(), "format", 2))) }
        #expect(throws: ThemeRefusal.unsupportedFormat) { try ThemeReader.read(data(changed(sampleTheme(), "format", "1"))) }
    }

    @Test("an unknown key is refused, anywhere")
    func refusesUnknownKey() {
        #expect(throws: ThemeRefusal.unknownKey("glow")) { try ThemeReader.read(data(changed(sampleTheme(), "glow", true))) }
        #expect(throws: ThemeRefusal.unknownKey("modes.dark.shadow")) {
            try ThemeReader.read(data(changed(sampleTheme(), "modes.dark.shadow", "#000000")))
        }
        #expect(throws: ThemeRefusal.unknownKey("shape.font")) {
            try ThemeReader.read(data(changed(sampleTheme(), "shape.font", "Comic")))
        }
    }

    @Test("a missing role or key is refused")
    func refusesMissingKey() {
        #expect(throws: ThemeRefusal.missingKey("modes.dark.error")) {
            try ThemeReader.read(data(changed(sampleTheme(), "modes.dark.error", nil)))
        }
        #expect(throws: ThemeRefusal.missingKey("shape")) { try ThemeReader.read(data(changed(sampleTheme(), "shape", nil))) }
        #expect(throws: ThemeRefusal.missingKey("defaultAccent")) {
            try ThemeReader.read(data(changed(sampleTheme(), "defaultAccent", nil)))
        }
    }

    @Test("a color that is not #RRGGBB, or a bad value, is refused")
    func refusesBadValue() {
        #expect(throws: ThemeRefusal.invalidValue("modes.dark.text")) {
            try ThemeReader.read(data(changed(sampleTheme(), "modes.dark.text", "#FFF")))
        }
        #expect(throws: ThemeRefusal.invalidValue("modes.dark.text")) {
            try ThemeReader.read(data(changed(sampleTheme(), "modes.dark.text", "url(https://exemple.test)")))
        }
        #expect(throws: ThemeRefusal.invalidValue("id")) { try ThemeReader.read(data(changed(sampleTheme(), "id", "../../etc"))) }
        #expect(throws: ThemeRefusal.invalidValue("shape.cardCorner")) {
            try ThemeReader.read(data(changed(sampleTheme(), "shape.cardCorner", 99)))
        }
        #expect(throws: ThemeRefusal.invalidValue("shape.cardCorner")) {
            try ThemeReader.read(data(changed(sampleTheme(), "shape.cardCorner", true)))
        }
        #expect(throws: ThemeRefusal.invalidValue("principalMode")) {
            try ThemeReader.read(data(changed(changed(sampleTheme(), "modes.light", nil), "principalMode", "light")))
        }
    }

    @Test("text that is too faint on a surface is refused, with the pair and the ratio")
    func refusesFaintText() throws {
        let faint = changed(sampleTheme(), "modes.dark.text", "#333333")
        do {
            _ = try ThemeReader.read(data(faint))
            Issue.record("a faint text was accepted")
        } catch let ThemeRefusal.lowContrast(problem) {
            #expect(problem.mode == .dark)
            #expect(problem.foreground == .text)
            #expect(problem.needed == 4.5)
            #expect(problem.ratio < 4.5)
        }
    }

    @Test("ink on the accent below 4.5:1 is refused, for every accent")
    func refusesFaintInkOnAccent() throws {
        var theme = sampleTheme()
        var accents = theme["accents"] as? [[String: Any]] ?? []
        accents[1]["dark"] = ["accent": "#FF6AD5", "onAccent": "#FFFFFF"]
        theme["accents"] = accents
        do {
            _ = try ThemeReader.read(data(theme))
            Issue.record("a faint ink on the accent was accepted")
        } catch let ThemeRefusal.lowContrast(problem) {
            #expect(problem.accentID == "rose")
            #expect(problem.foreground == .onAccent)
            #expect(problem.background == .accent)
        }
    }

    @Test("a state color below 3:1 is refused")
    func refusesFaintState() throws {
        do {
            _ = try ThemeReader.read(data(changed(sampleTheme(), "modes.light.stopped", "#D0C4B0")))
            Issue.record("a faint state was accepted")
        } catch let ThemeRefusal.lowContrast(problem) {
            #expect(problem.mode == .light)
            #expect(problem.foreground == .stopped)
            #expect(problem.needed == 3)
        }
    }

    /// Buttons draw secondary text ("Relaunch all · 0", a disabled main button) and accent text on
    /// `buttonFill`: it is a surface like the others (review of 2026-11-29).
    @Test("secondary text below 4.5:1 on the button fill is refused")
    func refusesFaintSecondaryTextOnButtons() throws {
        do {
            _ = try ThemeReader.read(data(changed(sampleTheme(), "modes.light.buttonFill", "#A89C88")))
            Issue.record("secondary text too faint on buttons was accepted")
        } catch let ThemeRefusal.lowContrast(problem) {
            #expect(problem.mode == .light)
            #expect(problem.foreground == .textSecondary)
            #expect(problem.background == .buttonFill)
        }
    }

    @Test("an accent below 3:1 on the button fill is refused")
    func refusesFaintAccentOnButtons() throws {
        var theme = changed(sampleTheme(), "modes.light.buttonFill", "#A89C88")
        theme = changed(theme, "modes.light.textSecondary", "#2A2118")
        theme = changed(theme, "modes.light.working", "#2A2118")
        do {
            _ = try ThemeReader.read(data(theme))
            Issue.record("an accent too faint on buttons was accepted")
        } catch let ThemeRefusal.lowContrast(problem) {
            #expect(problem.mode == .light)
            #expect(problem.foreground == .accent)
            #expect(problem.background == .buttonFill)
            #expect(problem.needed == 3)
        }
    }

    @Test("a bright line below 3:1 is refused")
    func refusesFaintBrightLine() throws {
        do {
            _ = try ThemeReader.read(data(changed(sampleTheme(), "modes.light.lineBright", "#D0C4B0")))
            Issue.record("a faint bright line was accepted")
        } catch let ThemeRefusal.lowContrast(problem) {
            #expect(problem.mode == .light)
            #expect(problem.foreground == .lineBright)
            #expect(problem.needed == 3)
        }
    }

    @Test("contrast follows the WCAG formula")
    func contrastFormula() throws {
        let black = try #require(ThemeColor(hex: "#000000"))
        let white = try #require(ThemeColor(hex: "#FFFFFF"))
        let gray = try #require(ThemeColor(hex: "#777777"))
        #expect(abs(ThemeColor.contrast(black, white) - 21) < 0.001)
        #expect(abs(ThemeColor.contrast(white, gray) - 4.48) < 0.01)
    }

    @Test("names fall back to the language, then English, then the first language")
    func nameFallback() {
        let names = LocalizedNames(["fr": "Nuit", "en": "Night", "pt-BR": "Noite"])
        #expect(names.text(for: "fr") == "Nuit")
        #expect(names.text(for: "fr-CA") == "Nuit")
        #expect(names.text(for: "pt-BR") == "Noite")
        #expect(names.text(for: "de") == "Night")
        #expect(LocalizedNames(["nb": "Natt", "da": "Nat"]).text(for: "ja") == "Nat")
    }
}

@Suite("Built-in themes")
struct BuiltInThemeTests {
    static let languages = ["ar", "bs", "da", "de", "en", "es", "fr", "it", "ja", "km", "ko", "nb", "pl", "pt-BR", "ru",
                            "th", "tr", "uk", "zh-Hans", "zh-Hant"]

    @Test("the four built-in files are read by the same reader, in order")
    func fourBuiltIns() {
        let themes = ThemeLibrary.builtInThemes()
        #expect(themes.map(\.id) == ["treelab.hud-bleu", "treelab.hud-noir-blanc", "treelab.douce", "treelab.doree"])
        #expect(ThemeLibrary.builtInRefusals().isEmpty)
    }

    @Test("the blue HUD is today's palette, dark only, and the default")
    func blueHUDIsToday() throws {
        let theme = try #require(ThemeLibrary.builtInThemes().first)
        #expect(theme.id == TreelabTheme.defaultID)
        #expect(theme.offeredModes == [.dark])
        let palette = theme.palette(mode: .dark, accentID: nil)
        #expect(palette[.background] == ThemeColor(hex: "#03080E"))
        #expect(palette[.accent] == ThemeColor(hex: "#4FDCFF"))
        #expect(palette[.waiting] == ThemeColor(hex: "#FFB547"))
    }

    @Test("the black and white HUD has five accents, fluo green first, and a warm light mode")
    func blackAndWhiteHUD() throws {
        let theme = try #require(ThemeLibrary.builtInThemes().first { $0.id == "treelab.hud-noir-blanc" })
        #expect(theme.accents.map(\.id) == ["vert-fluo", "bleu-electrique", "rose-neon", "violet-electrique", "or-doux"])
        #expect(theme.defaultAccentID == "vert-fluo")
        let paper = try #require(theme.modes[.light]?[.background])
        let (hue, saturation, _) = paper.hsl
        #expect((25...50).contains(hue))
        #expect(saturation >= 0.15)
    }

    @Test("every built-in name, description and accent name exists in the 20 languages")
    func twentyLanguages() {
        for theme in ThemeLibrary.builtInThemes() {
            #expect(Set(theme.names.values.keys) == Set(Self.languages), "\(theme.id) name")
            #expect(Set(theme.descriptions.map { Array($0.values.keys) } ?? []) == Set(Self.languages), "\(theme.id) description")
            for accent in theme.accents {
                #expect(Set(accent.names.values.keys) == Set(Self.languages), "\(theme.id) \(accent.id)")
            }
        }
    }
}

/// The two example files of `Packages/macOS/TreelabLanes/Examples`, given to try "Install a theme…".
@Suite("Example theme files")
struct ExampleThemeTests {
    static func example(_ name: String) throws -> Data {
        let folder = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Examples", isDirectory: true)
        return try Data(contentsOf: folder.appendingPathComponent("\(name).\(TreelabTheme.fileExtension)"))
    }

    @Test("Forest is a valid theme, dark and light, that no built-in theme shadows")
    func forestIsValid() throws {
        let theme = try ThemeReader.read(Self.example("foret"))
        #expect(theme.id == "exemple.foret")
        #expect(theme.offeredModes == [.dark, .light])
        #expect(!ThemeLibrary.builtInThemes().contains { $0.id == theme.id })
    }

    @Test("Mist is refused: its secondary text is too faint on the light background")
    func mistIsRefused() throws {
        do {
            _ = try ThemeReader.read(Self.example("brume"))
            Issue.record("Mist was accepted")
        } catch let ThemeRefusal.lowContrast(problem) {
            #expect(problem.mode == .light)
            #expect(problem.foreground == .textSecondary)
            #expect(problem.needed == 4.5)
        }
    }
}
