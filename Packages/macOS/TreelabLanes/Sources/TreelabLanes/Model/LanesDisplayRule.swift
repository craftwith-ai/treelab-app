/// When the lanes panel (sidebar indicators, lane banner) is on screen.
public enum LanesDisplayRule {
    /// What the rule reads of one window.
    public struct Window: Sendable, Equatable {
        /// A main window, the only kind that shows the lanes.
        public var showsLanes: Bool
        /// Ordered on screen (`isVisible`).
        public var onScreen: Bool
        /// In the Dock.
        public var miniaturized: Bool
        /// Some part of it is visible (`occlusionState` contains `.visible`).
        public var occlusionVisible: Bool

        /// Creates a window's traits.
        public init(showsLanes: Bool, onScreen: Bool, miniaturized: Bool, occlusionVisible: Bool) {
            self.showsLanes = showsLanes
            self.onScreen = onScreen
            self.miniaturized = miniaturized
            self.occlusionVisible = occlusionVisible
        }
    }

    /// Whether the panel is displayed: the Mac's session in front, its screens awake, the app shown, and
    /// at least one main window ordered on screen, not in the Dock and not entirely covered.
    /// - Parameters:
    ///   - appHidden: the app is hidden (⌘H, or hidden mode without its terminal).
    ///   - screensAsleep: the displays sleep.
    ///   - sessionActive: this macOS session is the one in front (no fast user switch away).
    ///   - windows: the app's windows.
    public static func isDisplayed(appHidden: Bool, screensAsleep: Bool, sessionActive: Bool, windows: [Window]) -> Bool {
        guard sessionActive, !screensAsleep, !appHidden else { return false }
        return windows.contains { $0.showsLanes && $0.onScreen && !$0.miniaturized && $0.occlusionVisible }
    }
}
