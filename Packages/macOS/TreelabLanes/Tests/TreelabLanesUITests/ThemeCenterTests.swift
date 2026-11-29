import Foundation
import SwiftUI
import Testing
import TreelabTheme
@testable import TreelabLanesUI

/// A valid installable theme (dark and light), in the same format as the built-in files.
private func sampleThemeData(id: String = "exemple.nuit") throws -> Data {
    var object = try #require(try JSONSerialization.jsonObject(with: builtInData("douce")) as? [String: Any])
    object["id"] = id
    object["name"] = ["en": "Night", "fr": "Nuit"]
    object["description"] = nil
    return try JSONSerialization.data(withJSONObject: object)
}

private func builtInData(_ name: String) throws -> Data {
    let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("Sources/TreelabTheme/Themes/\(name).treelabtheme")
    return try Data(contentsOf: folder)
}

@MainActor
@Suite("Theme center")
struct ThemeCenterTests {
    private func center(_ defaults: UserDefaults, folder: URL?, systemIsDark: Bool = true) -> TreelabThemeCenter {
        TreelabThemeCenter(library: ThemeLibrary(builtIns: ThemeLibrary.builtInThemes(), installedFolder: folder),
                           store: ThemeChoiceStore(defaults: defaults), systemIsDark: systemIsDark)
    }

    private func defaults() throws -> (UserDefaults, String) {
        let suite = "treelab.themecenter.tests.\(UUID().uuidString)"
        return (try #require(UserDefaults(suiteName: suite)), suite)
    }

    @Test("without a choice the screens draw the blue HUD, dark")
    func defaultIsBlueHUD() throws {
        let (store, suite) = try defaults()
        defer { store.removePersistentDomain(forName: suite) }
        let center = center(store, folder: nil, systemIsDark: false)
        #expect(center.resolved?.theme.id == TreelabTheme.defaultID)
        #expect(center.palette.isDark)
        #expect(center.palette.key == "treelab.hud-bleu/dark/")
    }

    @Test("a choice is saved and drawn again at the next launch")
    func choiceSurvivesRelaunch() throws {
        let (store, suite) = try defaults()
        defer { store.removePersistentDomain(forName: suite) }
        center(store, folder: nil).choose(ThemeChoice(themeID: "treelab.hud-noir-blanc", accentID: "rose-neon", mode: .light))
        let next = center(store, folder: nil)
        #expect(next.choice == ThemeChoice(themeID: "treelab.hud-noir-blanc", accentID: "rose-neon", mode: .light))
        #expect(next.palette.key == "treelab.hud-noir-blanc/light/rose-neon")
        #expect(!next.palette.isDark)
    }

    @Test("\"Like your Mac\" redraws when the Mac switches between light and dark")
    func followsMac() throws {
        let (store, suite) = try defaults()
        defer { store.removePersistentDomain(forName: suite) }
        let center = center(store, folder: nil, systemIsDark: true)
        center.choose(ThemeChoice(themeID: "treelab.douce", accentID: nil, mode: .system))
        #expect(center.palette.isDark)
        center.systemAppearanceChanged(isDark: false)
        #expect(!center.palette.isDark)
        #expect(center.palette.key == "treelab.douce/light/")
    }

    /// Compared with the file's own text, read here with JSONSerialization, not with the theme
    /// reader: a reader that swapped two roles or read one mode's colors into the other would
    /// otherwise draw wrong colors with a green test (review of 2026-11-29).
    @Test("every built-in theme × mode × accent draws exactly the colors written in its file")
    func paletteEqualsFile() throws {
        for name in ["hud-bleu", "hud-noir-blanc", "douce", "doree"] {
            let file = try #require(try JSONSerialization.jsonObject(with: builtInData(name)) as? [String: Any])
            let id = try #require(file["id"] as? String)
            let theme = try #require(ThemeLibrary.builtInThemes().first { $0.id == id })
            let modes = try #require(file["modes"] as? [String: [String: String]])
            let accents = file["accents"] as? [[String: Any]] ?? []
            #expect(Set(modes.keys) == Set(theme.offeredModes.map(\.rawValue)), "\(id) modes")
            for (modeName, written) in modes {
                let mode = try #require(ThemeMode(rawValue: modeName))
                let choices: [[String: Any]?] = accents.isEmpty ? [nil] : accents.map { $0 }
                for accent in choices {
                    var expected = written
                    let accentID = accent?["id"] as? String
                    if let accent {
                        let colors = try #require(accent[modeName] as? [String: String], "\(id) accent \(accentID ?? "?") \(modeName)")
                        expected["accent"] = colors["accent"]
                        expected["onAccent"] = colors["onAccent"]
                        expected["waiting"] = colors["accent"]
                    }
                    let resolved = try #require(ThemeResolver.resolve(ThemeChoice(themeID: id, accentID: accentID, mode: mode == .dark ? .dark : .light),
                                                                      among: [theme], systemIsDark: false))
                    let palette = HUDPalette(resolved)
                    #expect(expected.count == ThemeRole.allCases.count, "\(id) \(modeName): every role written")
                    for role in ThemeRole.allCases {
                        let hex = try #require(expected[role.rawValue], "\(id) \(modeName) \(role)")
                        #expect(palette.color(role) == Self.color(hex), "\(id) \(modeName) \(accentID ?? "-") \(role): file \(hex)")
                    }
                    #expect(palette.isDark == (mode == .dark))
                    #expect(palette.shape == theme.shape)
                }
            }
        }
    }

    /// `#RRGGBB` read without the theme reader.
    private static func color(_ hex: String) -> Color {
        let value = Int(hex.dropFirst(), radix: 16) ?? -1
        return Color(.sRGB, red: Double((value >> 16) & 0xFF) / 255, green: Double((value >> 8) & 0xFF) / 255,
                     blue: Double(value & 0xFF) / 255, opacity: 1)
    }

    /// cmux's own Light/Dark setting (⌘, › Appearance) forces the whole app's appearance; "Like your
    /// Mac" must still follow the Mac, not that setting (review of 2026-11-29).
    @Test("\"Like your Mac\" reads the Mac's appearance, even when the app forces its own")
    func likeYourMacIgnoresTheAppSetting() {
        #expect(!TreelabThemeCenter.macIsDark(appForcesAppearance: true, appIsDark: true, macInterfaceStyle: nil))
        #expect(TreelabThemeCenter.macIsDark(appForcesAppearance: true, appIsDark: false, macInterfaceStyle: "Dark"))
        #expect(TreelabThemeCenter.macIsDark(appForcesAppearance: false, appIsDark: true, macInterfaceStyle: nil))
        #expect(!TreelabThemeCenter.macIsDark(appForcesAppearance: false, appIsDark: false, macInterfaceStyle: "Dark"))
    }

    @Test("installing a file adds the theme and chooses it; removing it brings back the blue HUD")
    func installAndRemove() throws {
        let (store, suite) = try defaults()
        defer { store.removePersistentDomain(forName: suite) }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("treelab-center-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let source = folder.appendingPathComponent("nuit.treelabtheme")
        try sampleThemeData().write(to: source)
        let center = center(store, folder: folder.appendingPathComponent("Themes"))
        try center.install(from: source)
        #expect(center.themes.map(\.id).last == "exemple.nuit")
        #expect(center.choice.themeID == "exemple.nuit")
        #expect(center.isInstalled(try #require(center.themes.last)))
        #expect(!center.isInstalled(try #require(center.themes.first)))
        try center.remove(id: "exemple.nuit")
        #expect(center.themes.count == 4)
        #expect(center.resolved?.theme.id == TreelabTheme.defaultID)
        #expect(ThemeChoiceStore(defaults: store).load()?.themeID == TreelabTheme.defaultID)
    }

    @Test("a chosen theme whose file disappeared falls back to the blue HUD, and says so")
    func missingFileFallsBack() throws {
        let (store, suite) = try defaults()
        defer { store.removePersistentDomain(forName: suite) }
        ThemeChoiceStore(defaults: store).save(ThemeChoice(themeID: "parti.ailleurs", accentID: nil, mode: .dark))
        let center = center(store, folder: nil)
        #expect(center.resolved?.theme.id == TreelabTheme.defaultID)
        #expect(center.resolved?.fellBack == true)
    }

    @Test("a demo launch imposes its theme without saving it")
    func demoThemeIsNotSaved() throws {
        let (store, suite) = try defaults()
        defer { store.removePersistentDomain(forName: suite) }
        let center = center(store, folder: nil)
        let choice = try #require(AccountDemoLaunch.theme("treelab.hud-noir-blanc,or-doux,light"))
        #expect(choice == ThemeChoice(themeID: "treelab.hud-noir-blanc", accentID: "or-doux", mode: .light))
        #expect(AccountDemoLaunch.theme("treelab.doree") == ThemeChoice(themeID: "treelab.doree", accentID: nil, mode: .system))
        center.configure(store: ThemeChoiceStore(defaults: store), themesFolder: nil, choice: choice)
        center.choose(ThemeChoice(themeID: "treelab.douce", accentID: nil, mode: .dark))
        #expect(ThemeChoiceStore(defaults: store).load() == nil)
        #expect(center.palette.key == "treelab.douce/dark/")
    }
}
