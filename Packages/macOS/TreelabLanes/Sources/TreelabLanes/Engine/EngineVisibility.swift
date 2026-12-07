public import Foundation

/// When Treelab (the engine) shows itself. The private Treelab app launches the engine hidden
/// (`open -g -j Treelab.app --args --hidden`) and talks to it by messages only (engine contract v1).
///
/// Decided by Alex on 2026-11-30 (lot 23), then 2026-12-01 (reglages-caches lot 01: « on ne doit voir dans le dock
/// qu'une seule application, celle qui donne accès au front »): hidden means no Dock icon and no menu bar icon, ever,
/// and no window at launch; "Open the terminal" and "Open the settings" show their window, still without a Dock icon;
/// closing the terminal hides it, ⌘Q hides every window, and only a stop message (or the end of the macOS session)
/// quits; "Always visible" turns the engine back into the ordinary app. Launched without `--hidden`, the engine is the
/// app it always was, upstream's own settings included.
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
        /// Every window of the engine goes off screen (terminal, settings, any other); nothing stops.
        case hideWindows
    }

    /// What tells a window a person sees from the engine's helpers (`isPersonWindow`).
    public struct WindowTraits: Sendable, Equatable {
        public var titled: Bool
        public var normalLevel: Bool
        public var panel: Bool
        /// A sheet or a child window: it goes with its parent.
        public var attached: Bool
        public var transparent: Bool

        public init(titled: Bool, normalLevel: Bool, panel: Bool, attached: Bool, transparent: Bool) {
            self.titled = titled
            self.normalLevel = normalLevel
            self.panel = panel
            self.attached = attached
            self.transparent = transparent
        }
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

    /// Hidden mode never shows the engine's Dock icon: the private app is the only one in the Dock.
    public var showsDockIcon: Bool {
        switch mode {
        case .hidden: false
        case .visible: !upstreamMenuBarOnly
        }
    }

    public var showsMenuBarIcon: Bool {
        switch mode {
        case .hidden: false
        case .visible: upstreamMenuBarOnly || upstreamShowsMenuBarExtra
        }
    }

    /// Hidden mode with no terminal asked on screen: being hidden in macOS's sense (`open -j`, or the hide that gives
    /// the front back) serves nothing, so the engine leaves that state without coming forward. With the terminal asked,
    /// a hide (⌘H) is the person's: "Open the terminal" brings it back.
    public var unhidesWithoutActivation: Bool {
        mode == .hidden && !terminalShown
    }

    /// Launched by the private app (`open -g -j … --hidden`) with "Always Visible" on, the engine is the ordinary app: its
    /// launch window comes on screen, leaving `-j`'s hidden state without asking for the front (`-g` keeps it behind).
    /// A plain `open -j` without `--hidden` stays hidden, as for any Mac app.
    public var launchUnhidesWithoutActivation: Bool {
        launchedHidden && alwaysVisible
    }

    /// After a death, upstream asks in a modal alert whether to reopen the agent sessions the saved session did not bring
    /// back (when its automatic resume is off). Hidden with no terminal shown, nobody is there to answer and the alert
    /// would put an engine window on screen: the engine does not ask. Those sessions stay reachable through
    /// `cmux session restore --session <id>` and the socket's `session.agent_recovery.*` (engine contract v2 § 5).
    public var asksBeforeRecoveringAgents: Bool {
        !(mode == .hidden && !terminalShown)
    }

    /// A window a person sees besides the terminal's (settings, About, an editor…): titled, at the normal level, not a
    /// panel, not attached to another window, not transparent. The browser's prewarm window (borderless, transparent)
    /// does not count.
    public static func isPersonWindow(_ traits: WindowTraits) -> Bool {
        traits.titled && traits.normalLevel && !traits.panel && !traits.attached && !traits.transparent
    }

    /// In hidden mode, closing the last main window (its close button, or `exit` in its last shell) hides the
    /// terminal: its terminals and agents go on. Another window, say a second one opened by ⌘N, closes as usual.
    public func closeHidesTerminal(isLastMainWindow: Bool) -> Bool {
        mode == .hidden && isLastMainWindow
    }

    /// How a new main window comes on screen (`AppDelegate.createMainWindow`).
    public enum WindowArrival: Sendable, Equatable {
        /// Hidden mode with no terminal asked: the window exists, kept off screen until "Open the terminal".
        case staysOffScreen
        /// A creation without focus intent (the socket, the menu's session reopen): ordered front, the focus left alone.
        case ordersFront
        /// Shown and made the engine's key window; whether the engine comes forward is left to macOS's launch.
        case becomesKeyWithoutFront
        /// Shown, made key, then the engine asks for the front cooperatively (macOS 14's `NSApp.activate()`): macOS grants
        /// it only when the launcher yielded the front (a person's double-click, the Dock), never to `open -g` nor to a
        /// script's `open`, which leave the engine behind.
        case becomesKeyThenAsksFront
        /// Shown, made key, and the engine asks for the front.
        case comesForward
    }

    /// `activationAsked`: the creation asks for the window's focus. `activationSuppressed`: a socket command without
    /// focus intent is running. `atLaunch`: a window the launch itself creates (the first one, then the other windows
    /// of the saved session).
    ///
    /// panneau-sobre lot 03 (Alex, 2026-12-06): the launch's window never forces the front, so `open -g` leaves the
    /// engine behind and `open -j` keeps it hidden. Launched as an agent (`LSUIElement`), the engine is never brought
    /// forward by macOS's own launch request, which comes before its first window; so (Alex, 2026-12-07, « Demande
    /// polie ») a launch without `--hidden` then asks cooperatively, which macOS grants to a person's double-click or the
    /// Dock only. Launched with `--hidden`, the private app decides: nothing is asked. A window asked later by a gesture
    /// (⌘N, the menu bar) still comes forward.
    public func windowArrival(activationAsked: Bool, activationSuppressed: Bool, atLaunch: Bool) -> WindowArrival {
        if mode == .hidden, !terminalShown { return .staysOffScreen }
        if !activationAsked || activationSuppressed { return .ordersFront }
        guard atLaunch else { return .comesForward }
        return launchedHidden ? .becomesKeyWithoutFront : .becomesKeyThenAsksFront
    }

    /// `appActive`: the app is the front app when the reopen arrives (an `open -g` leaves it in the background).
    /// `otherWindowShown`: another window of the engine is on screen (the settings opened by `engine.open_settings`);
    /// the engine may then be in front already, so being active says nothing and the terminal stays as it was.
    public func reopenAction(appActive: Bool, otherWindowShown: Bool) -> ReopenAction {
        guard mode == .hidden, !terminalShown else { return .upstream }
        return appActive && !otherWindowShown ? .showTerminal : .stayHidden
    }

    /// What a quit request does. `sessionEnding` is a quit sent by macOS for a logout, restart or shutdown.
    public func quitDecision(stopRequested: Bool, sessionEnding: Bool) -> QuitDecision {
        if mode == .hidden, !stopRequested, !sessionEnding {
            return .hideWindows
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
