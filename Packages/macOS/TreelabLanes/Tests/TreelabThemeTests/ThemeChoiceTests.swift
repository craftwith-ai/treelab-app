import Foundation
import Testing
@testable import TreelabTheme

@Suite("Theme choice and resolution")
struct ThemeChoiceTests {
    private func themes() throws -> [TreelabTheme] {
        try ThemeLibrary.builtInThemes() + [ThemeReader.read(data(sampleTheme()))]
    }

    @Test("no choice gives the blue HUD, dark")
    func defaultIsBlueHUD() throws {
        let resolved = ThemeResolver.resolve(nil, among: try themes(), systemIsDark: false)!
        #expect(resolved.theme.id == TreelabTheme.defaultID)
        #expect(resolved.mode == .dark)
        #expect(!resolved.fellBack)
    }

    @Test("\"Like your Mac\" follows the Mac's appearance")
    func systemModeFollowsMac() throws {
        let choice = ThemeChoice(themeID: "treelab.douce", accentID: nil, mode: .system)
        #expect(ThemeResolver.resolve(choice, among: try themes(), systemIsDark: true)!.mode == .dark)
        #expect(ThemeResolver.resolve(choice, among: try themes(), systemIsDark: false)!.mode == .light)
        let fixed = ThemeChoice(themeID: "treelab.douce", accentID: nil, mode: .light)
        #expect(ThemeResolver.resolve(fixed, among: try themes(), systemIsDark: true)!.mode == .light)
    }

    @Test("a mode the theme does not have gives its only mode")
    func missingModeGivesOnlyMode() throws {
        let choice = ThemeChoice(themeID: TreelabTheme.defaultID, accentID: nil, mode: .light)
        #expect(ThemeResolver.resolve(choice, among: try themes(), systemIsDark: false)!.mode == .dark)
    }

    @Test("a chosen accent replaces accent, ink on accent and waiting")
    func accentReplacesRoles() throws {
        let choice = ThemeChoice(themeID: "exemple.nuit", accentID: "rose", mode: .dark)
        let resolved = ThemeResolver.resolve(choice, among: try themes(), systemIsDark: false)!
        #expect(resolved.accentID == "rose")
        #expect(resolved.palette[.accent] == ThemeColor(hex: "#FF6AD5"))
        #expect(resolved.palette[.waiting] == ThemeColor(hex: "#FF6AD5"))
        #expect(resolved.palette[.onAccent] == ThemeColor(hex: "#000000"))
        #expect(resolved.palette[.working] == ThemeColor(hex: "#C8C8C8"))
    }

    @Test("an unknown accent gives the theme's default accent")
    func unknownAccentGivesDefault() throws {
        let choice = ThemeChoice(themeID: "exemple.nuit", accentID: "jaune", mode: .dark)
        #expect(ThemeResolver.resolve(choice, among: try themes(), systemIsDark: false)!.accentID == "vert")
    }

    @Test("no theme at all gives nothing, never a crash")
    func noThemeGivesNothing() {
        #expect(ThemeResolver.resolve(nil, among: [], systemIsDark: false) == nil)
    }

    @Test("a theme that disappeared gives the blue HUD, and says so")
    func missingThemeFallsBack() throws {
        let choice = ThemeChoice(themeID: "parti.ailleurs", accentID: nil, mode: .light)
        let resolved = ThemeResolver.resolve(choice, among: try themes(), systemIsDark: false)!
        #expect(resolved.theme.id == TreelabTheme.defaultID)
        #expect(resolved.fellBack)
    }

    @Test("the choice is saved and read back; a damaged one reads as no choice")
    func choiceStore() throws {
        let suite = "treelab.theme.tests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = ThemeChoiceStore(defaults: defaults)
        #expect(store.load() == nil)
        let choice = ThemeChoice(themeID: "treelab.hud-noir-blanc", accentID: "rose-neon", mode: .system)
        store.save(choice)
        #expect(ThemeChoiceStore(defaults: defaults).load() == choice)
        defaults.set(Data("{".utf8), forKey: ThemeChoiceStore.key)
        #expect(store.load() == nil)
    }
}

@Suite("Installed themes")
struct ThemeLibraryTests {
    @Test("installing copies a valid file into the themes folder, by its id")
    func installsValidFile() throws {
        let folder = temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let source = folder.appendingPathComponent("telechargé.treelabtheme")
        try data(sampleTheme()).write(to: source)
        let themesFolder = folder.appendingPathComponent("Themes", isDirectory: true)
        let library = ThemeLibrary(builtIns: ThemeLibrary.builtInThemes(), installedFolder: themesFolder)
        let theme = try library.install(from: source)
        #expect(theme.id == "exemple.nuit")
        #expect(FileManager.default.fileExists(atPath: themesFolder.appendingPathComponent("exemple.nuit.treelabtheme").path))
        #expect(library.installed().themes.map(\.id) == ["exemple.nuit"])
        #expect(library.all.map(\.id).last == "exemple.nuit")
    }

    @Test("a refused file is not copied")
    func refusedFileIsNotCopied() throws {
        let folder = temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let source = folder.appendingPathComponent("illisible.treelabtheme")
        try data(changed(sampleTheme(), "modes.dark.text", "#222222")).write(to: source)
        let themesFolder = folder.appendingPathComponent("Themes", isDirectory: true)
        let library = ThemeLibrary(builtIns: ThemeLibrary.builtInThemes(), installedFolder: themesFolder)
        #expect(throws: ThemeRefusal.self) { try library.install(from: source) }
        #expect(library.installed().themes.isEmpty)
        #expect((try? FileManager.default.contentsOfDirectory(atPath: themesFolder.path))?.isEmpty ?? true)
    }

    @Test("a file with a built-in theme's id is refused")
    func refusesBuiltInID() throws {
        let folder = temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let source = folder.appendingPathComponent("faux.treelabtheme")
        try data(sampleTheme(id: "treelab.doree")).write(to: source)
        let library = ThemeLibrary(builtIns: ThemeLibrary.builtInThemes(), installedFolder: folder.appendingPathComponent("Themes"))
        #expect(throws: ThemeRefusal.sameIDAsBuiltIn("treelab.doree")) { try library.install(from: source) }
    }

    @Test("a file too large is refused without being read")
    func refusesLargeFileOnDisk() throws {
        let folder = temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let source = folder.appendingPathComponent("gros.treelabtheme")
        try Data(repeating: 0x20, count: ThemeReader.maximumBytes + 10).write(to: source)
        let library = ThemeLibrary(builtIns: [], installedFolder: folder.appendingPathComponent("Themes"))
        #expect(throws: ThemeRefusal.tooLarge(bytes: ThemeReader.maximumBytes + 10)) { try library.install(from: source) }
    }

    @Test("removing takes away an installed theme only")
    func removesInstalledOnly() throws {
        let folder = temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let source = folder.appendingPathComponent("a.treelabtheme")
        try data(sampleTheme()).write(to: source)
        let library = ThemeLibrary(builtIns: ThemeLibrary.builtInThemes(), installedFolder: folder.appendingPathComponent("Themes"))
        _ = try library.install(from: source)
        #expect(throws: ThemeRefusal.notInstalled("treelab.hud-bleu")) { try library.remove(id: "treelab.hud-bleu") }
        try library.remove(id: "exemple.nuit")
        #expect(library.installed().themes.isEmpty)
        #expect(FileManager.default.fileExists(atPath: source.path))
    }

    @Test("a broken file in the themes folder is listed as refused, the others still load")
    func brokenInstalledFileIsListed() throws {
        let folder = temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        try data(sampleTheme()).write(to: folder.appendingPathComponent("exemple.nuit.treelabtheme"))
        try Data("{".utf8).write(to: folder.appendingPathComponent("casse.treelabtheme"))
        try Data("ignoré".utf8).write(to: folder.appendingPathComponent("notes.txt"))
        let library = ThemeLibrary(builtIns: [], installedFolder: folder)
        let installed = library.installed()
        #expect(installed.themes.map(\.id) == ["exemple.nuit"])
        #expect(installed.refused == [RefusedThemeFile(fileName: "casse.treelabtheme", refusal: .notJSON)])
    }
}
