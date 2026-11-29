public import AppKit
public import Foundation
public import Observation
public import TreelabTheme

/// The theme Treelab draws with: the built-in and installed themes, the person's choice and the
/// Mac's appearance for "Like your Mac". Every Treelab screen reads ``palette``; a change redraws
/// them at once.
@MainActor
@Observable
public final class TreelabThemeCenter {
    /// The center of this app.
    public static let shared = TreelabThemeCenter(
        library: ThemeLibrary(builtIns: ThemeLibrary.builtInThemes(), installedFolder: nil),
        store: nil,
        systemIsDark: TreelabThemeCenter.macIsDark()
    )

    /// The palette of the theme drawn now.
    public private(set) var palette: HUDPalette
    /// The theme drawn now (`nil` only for a damaged app without its theme files).
    public private(set) var resolved: ResolvedTheme?
    /// The person's choice (the standard one when none is saved).
    public private(set) var choice: ThemeChoice
    /// Built-in themes, then installed ones.
    public private(set) var themes: [TreelabTheme] = []
    /// Files of the themes folder that were refused.
    public private(set) var refusedFiles: [RefusedThemeFile] = []
    /// The Mac's appearance.
    public private(set) var systemIsDark: Bool

    private var library: ThemeLibrary
    private var store: ThemeChoiceStore?
    @ObservationIgnored private var appearanceObservation: NSKeyValueObservation?
    @ObservationIgnored private var macThemeObserver: (any NSObjectProtocol)?

    /// Creates a center.
    /// - Parameters:
    ///   - library: the built-in themes and the themes folder.
    ///   - store: where the choice is saved (`nil`: kept in memory).
    ///   - systemIsDark: the Mac's appearance now.
    public init(library: ThemeLibrary, store: ThemeChoiceStore?, systemIsDark: Bool) {
        self.library = library
        self.store = store
        self.systemIsDark = systemIsDark
        choice = store?.load() ?? .standard
        palette = .emergency
        reload()
    }

    /// Points the center at this launch's preferences and themes folder, then reads them.
    /// - Parameters:
    ///   - store: where the choice is saved.
    ///   - themesFolder: the folder of installed themes (from `AppBranding`), `nil` to turn installing off.
    ///   - choice: a choice imposed by a demo launch (not saved), or `nil`.
    public func configure(store: ThemeChoiceStore, themesFolder: URL?, choice imposed: ThemeChoice? = nil) {
        library = ThemeLibrary(builtIns: library.builtIns, installedFolder: themesFolder)
        self.store = imposed == nil ? store : nil
        choice = imposed ?? store.load() ?? .standard
        reload()
    }

    /// The folder of installed themes, `nil` when installing is off.
    public var themesFolder: URL? {
        library.installedFolder
    }

    /// `true` for a theme the person installed (it can be removed).
    public func isInstalled(_ theme: TreelabTheme) -> Bool {
        !library.builtIns.contains { $0.id == theme.id }
    }

    /// Chooses `choice`, saves it and redraws.
    public func choose(_ choice: ThemeChoice) {
        self.choice = choice
        store?.save(choice)
        resolve()
    }

    /// Installs the theme file at `url` and chooses it.
    /// - Returns: the theme installed.
    /// - Throws: ``ThemeRefusal``, with nothing installed.
    @discardableResult
    public func install(from url: URL) throws -> TreelabTheme {
        let theme = try library.install(from: url)
        reload()
        choose(ThemeChoice(themeID: theme.id, accentID: nil, mode: choice.mode))
        return theme
    }

    /// Removes the installed theme `id`; the blue HUD stands in if it was chosen.
    public func remove(id: String) throws {
        try library.remove(id: id)
        if choice.themeID == id { choice = ThemeChoice(themeID: TreelabTheme.defaultID, accentID: nil, mode: choice.mode); store?.save(choice) }
        reload()
    }

    /// Reads the themes folder again and redraws.
    public func reload() {
        let installed = library.installed()
        themes = library.builtIns + installed.themes
        refusedFiles = installed.refused
        resolve()
    }

    /// Tells the center the Mac's appearance changed.
    public func systemAppearanceChanged(isDark: Bool) {
        guard isDark != systemIsDark else { return }
        systemIsDark = isDark
        resolve()
    }

    /// Follows the Mac's appearance from now on (for "Like your Mac").
    public func followMacAppearance() {
        guard appearanceObservation == nil else { return }
        appearanceObservation = NSApplication.shared.observe(\.effectiveAppearance, options: [.new]) { _, _ in
            Task { @MainActor in TreelabThemeCenter.shared.systemAppearanceChanged(isDark: TreelabThemeCenter.macIsDark()) }
        }
        // When the app forces its own Light/Dark, its appearance no longer moves with the Mac's: the Mac says so here.
        macThemeObserver = DistributedNotificationCenter.default().addObserver(
            forName: Notification.Name("AppleInterfaceThemeChangedNotification"), object: nil, queue: .main
        ) { _ in
            Task { @MainActor in TreelabThemeCenter.shared.systemAppearanceChanged(isDark: TreelabThemeCenter.macIsDark()) }
        }
        systemAppearanceChanged(isDark: Self.macIsDark())
    }

    private func resolve() {
        resolved = ThemeResolver.resolve(choice, among: themes, systemIsDark: systemIsDark)
        palette = resolved.map(HUDPalette.init) ?? .emergency
    }

    private static func macIsDark() -> Bool {
        let appearance = NSApp?.effectiveAppearance ?? NSAppearance.currentDrawing()
        let style = UserDefaults.standard.persistentDomain(forName: UserDefaults.globalDomain)?["AppleInterfaceStyle"] as? String
        return macIsDark(appForcesAppearance: NSApp?.appearance != nil,
                         appIsDark: appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua, macInterfaceStyle: style)
    }

    /// The Mac's appearance.
    /// - Parameters:
    ///   - appForcesAppearance: `true` when the app's own Light/Dark setting overrides the Mac's.
    ///   - appIsDark: the app's live appearance.
    ///   - macInterfaceStyle: the Mac's `AppleInterfaceStyle` (`"Dark"`, or `nil` in light).
    static func macIsDark(appForcesAppearance: Bool, appIsDark: Bool, macInterfaceStyle: String?) -> Bool {
        // Not forced, the app's live appearance is the Mac's and stays fresh on scripted changes.
        guard appForcesAppearance else { return appIsDark }
        return macInterfaceStyle?.caseInsensitiveCompare("Dark") == .orderedSame
    }
}
