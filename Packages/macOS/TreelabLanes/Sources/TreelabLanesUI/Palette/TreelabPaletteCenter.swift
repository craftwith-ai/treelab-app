import AppKit
import Foundation
public import Observation

/// The palette Treelab draws with: Dorée, dark or light like the Mac. The lanes' indicators and
/// banner read ``palette``; when the Mac switches between light and dark, they are redrawn at once
/// (the app calls ``followMacAppearance()`` at launch).
@MainActor
@Observable
public final class TreelabPaletteCenter {
    /// The center of this app.
    public static let shared = TreelabPaletteCenter(systemIsDark: TreelabPaletteCenter.macIsDark())

    /// The palette drawn now.
    public private(set) var palette: HUDPalette
    /// The Mac's appearance.
    public private(set) var systemIsDark: Bool

    @ObservationIgnored private var appearanceObservation: NSKeyValueObservation?
    @ObservationIgnored private var macThemeObserver: (any NSObjectProtocol)?

    /// Creates a center.
    /// - Parameter systemIsDark: the Mac's appearance now.
    public init(systemIsDark: Bool) {
        self.systemIsDark = systemIsDark
        palette = .doree(isDark: systemIsDark)
    }

    /// Tells the center the Mac's appearance changed.
    public func systemAppearanceChanged(isDark: Bool) {
        guard isDark != systemIsDark else { return }
        systemIsDark = isDark
        palette = .doree(isDark: isDark)
    }

    /// Follows the Mac's appearance from now on.
    public func followMacAppearance() {
        guard appearanceObservation == nil else { return }
        appearanceObservation = NSApplication.shared.observe(\.effectiveAppearance, options: [.new]) { _, _ in
            Task { @MainActor in TreelabPaletteCenter.shared.systemAppearanceChanged(isDark: TreelabPaletteCenter.macIsDark()) }
        }
        // When the app forces its own Light/Dark, its appearance no longer moves with the Mac's: the Mac says so here.
        macThemeObserver = DistributedNotificationCenter.default().addObserver(
            forName: Notification.Name("AppleInterfaceThemeChangedNotification"), object: nil, queue: .main
        ) { _ in
            Task { @MainActor in TreelabPaletteCenter.shared.systemAppearanceChanged(isDark: TreelabPaletteCenter.macIsDark()) }
        }
        systemAppearanceChanged(isDark: Self.macIsDark())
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
