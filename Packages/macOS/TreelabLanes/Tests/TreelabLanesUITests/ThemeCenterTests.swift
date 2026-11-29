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

    @Test("every built-in theme × mode × accent draws exactly the colors of its file")
    func paletteEqualsFile() throws {
        for theme in ThemeLibrary.builtInThemes() {
            for mode in theme.offeredModes {
                for accent in theme.accents.isEmpty ? [nil] : theme.accents.map(\.id) {
                    let resolved = try #require(ThemeResolver.resolve(ThemeChoice(themeID: theme.id, accentID: accent, mode: mode == .dark ? .dark : .light),
                                                                      among: [theme], systemIsDark: false))
                    let palette = HUDPalette(resolved)
                    let file = theme.palette(mode: mode, accentID: accent)
                    let drawn: [(ThemeRole, Color)] = [(.background, palette.background), (.bar, palette.bar), (.card, palette.card),
                        (.cardRaised, palette.cardRaised), (.buttonFill, palette.buttonFill), (.line, palette.line),
                        (.lineBright, palette.lineBright), (.text, palette.text), (.textSecondary, palette.textSecondary),
                        (.accent, palette.accent), (.onAccent, palette.onAccent), (.working, palette.working),
                        (.waiting, palette.waiting), (.stopped, palette.stopped), (.error, palette.error)]
                    for (role, color) in drawn {
                        #expect(color == Color(file[role]), "\(theme.id) \(mode) \(accent ?? "-") \(role)")
                    }
                    #expect(palette.isDark == (mode == .dark))
                    #expect(palette.shape == theme.shape)
                }
            }
        }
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
