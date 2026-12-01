public import Foundation

/// When Treelab (the engine) shows itself. The private Treelab app launches the engine hidden
/// (`open -g -j Treelab.app --args --hidden`) and talks to it by messages only (engine contract v1).
///
/// Decided by Alex on 2026-11-30 (lot 23): hidden means no Dock icon, no menu bar icon and no window
/// at launch; "Open the terminal" shows the window with a Dock icon while it is shown; closing it or
/// ⌘Q only hides the terminal, and only a stop message (or the end of the macOS session) quits;
/// "Always visible" turns the engine back into the ordinary app. Launched without `--hidden`, the
/// engine is the app it always was, upstream's own settings included.
public struct EngineVisibility: Sendable, Equatable {
    /// The launch argument the private app passes to ask for a hidden launch.
    public static let hiddenLaunchArgument = "--hidden"
    /// The engine's own setting (its defaults domain), read and changed by its settings and by message.
    public static let alwaysVisibleDefaultsKey = "treelabEngineAlwaysVisible"

    public enum Mode: String, Sendable, Codable {
        case hidden
        case visible
    }

    public enum QuitDecision: Sendable, Equatable {
        case quit
        case hideTerminal
    }

    /// What a reopen (a second `open` of the running engine, a Finder double-click) does.
    public enum ReopenAction: Sendable, Equatable {
        /// Upstream's reopen: show the windows, create one if none.
        case upstream
        /// Hidden and launched again in the background (the private app's `open -g -j … --hidden`): nothing to show.
        case stayHidden
        /// Hidden, and the reopen brought the app to the front (a person opened Treelab.app): "Open the terminal".
        case showTerminal
    }

    public var launchedHidden: Bool
    public var alwaysVisible: Bool
    /// A main terminal window is on screen.
    public var terminalShown: Bool
    /// Upstream's "Menu Bar Only" setting (no Dock icon, menu bar icon instead).
    public var upstreamMenuBarOnly: Bool
    /// Upstream's "Show in Menu Bar" setting.
    public var upstreamShowsMenuBarExtra: Bool

    public init(
        launchedHidden: Bool,
        alwaysVisible: Bool,
        terminalShown: Bool,
        upstreamMenuBarOnly: Bool = false,
        upstreamShowsMenuBarExtra: Bool = true
    ) {
        self.launchedHidden = launchedHidden
        self.alwaysVisible = alwaysVisible
        self.terminalShown = terminalShown
        self.upstreamMenuBarOnly = upstreamMenuBarOnly
        self.upstreamShowsMenuBarExtra = upstreamShowsMenuBarExtra
    }

    /// True when an argument after the program path is exactly `--hidden`.
    public static func launchedHidden(arguments: [String]) -> Bool {
        arguments.dropFirst().contains(hiddenLaunchArgument)
    }

    /// The launch arguments upstream reads as an explicit open intent (which skips restoring the last session): every
    /// argument after the program path except macOS's `-psn_…` and the engine's own `--hidden`. The private app launches
    /// and relaunches the engine with `--hidden` (contract v1 § 2, v2 § 3), and that relaunch must bring the session back.
    public static func openIntentArguments(_ arguments: [String]) -> [String] {
        arguments.dropFirst().filter { !$0.hasPrefix("-psn_") && $0 != hiddenLaunchArgument }
    }

    public static func alwaysVisible(in defaults: UserDefaults) -> Bool {
        defaults.bool(forKey: alwaysVisibleDefaultsKey)
    }

    public var mode: Mode {
        launchedHidden && !alwaysVisible ? .hidden : .visible
    }

    public var showsDockIcon: Bool {
        switch mode {
        case .hidden: terminalShown
        case .visible: !upstreamMenuBarOnly
        }
    }

    public var showsMenuBarIcon: Bool {
        switch mode {
        case .hidden: false
        case .visible: upstreamMenuBarOnly || upstreamShowsMenuBarExtra
        }
    }

    /// In hidden mode, closing the last main window (its close button, or `exit` in its last shell) hides the
    /// terminal: its terminals and agents go on. Another window, say a second one opened by ⌘N, closes as usual.
    public func closeHidesTerminal(isLastMainWindow: Bool) -> Bool {
        mode == .hidden && isLastMainWindow
    }

    /// `appActive`: the app is the front app when the reopen arrives (an `open -g` leaves it in the background).
    public func reopenAction(appActive: Bool) -> ReopenAction {
        guard mode == .hidden, !terminalShown else { return .upstream }
        return appActive ? .showTerminal : .stayHidden
    }

    /// What a quit request does. `sessionEnding` is a quit sent by macOS for a logout, restart or shutdown.
    public func quitDecision(stopRequested: Bool, sessionEnding: Bool) -> QuitDecision {
        if mode == .hidden, !stopRequested, !sessionEnding {
            return .hideTerminal
        }
        return .quit
    }
}

/// The answer to `engine.status` (and the other `engine.*` requests), engine contract v1.
public struct EngineStatus: Codable, Sendable, Equatable {
    public var contract: Int
    public var mode: EngineVisibility.Mode
    public var launchedHidden: Bool
    public var alwaysVisible: Bool
    public var terminalShown: Bool
    public var dockIcon: Bool
    public var menuBarIcon: Bool
    public var pid: Int32

    public init(
        contract: Int = 1,
        mode: EngineVisibility.Mode,
        launchedHidden: Bool,
        alwaysVisible: Bool,
        terminalShown: Bool,
        dockIcon: Bool,
        menuBarIcon: Bool,
        pid: Int32
    ) {
        self.contract = contract
        self.mode = mode
        self.launchedHidden = launchedHidden
        self.alwaysVisible = alwaysVisible
        self.terminalShown = terminalShown
        self.dockIcon = dockIcon
        self.menuBarIcon = menuBarIcon
        self.pid = pid
    }

    enum CodingKeys: String, CodingKey {
        case contract, mode, pid
        case launchedHidden = "launched_hidden"
        case alwaysVisible = "always_visible"
        case terminalShown = "terminal_shown"
        case dockIcon = "dock_icon"
        case menuBarIcon = "menu_bar_icon"
    }

    /// Sorted keys, no spaces: the same status always gives the same bytes.
    public func jsonData() -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return (try? encoder.encode(self)) ?? Data("{}".utf8)
    }

    /// The same fields as a dictionary, for the socket's JSON answer: decoded from `jsonData()`, one encoding only.
    public var dictionary: [String: Any] {
        (try? JSONSerialization.jsonObject(with: jsonData())) as? [String: Any] ?? [:]
    }
}
