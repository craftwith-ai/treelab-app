public import Foundation
import os

/// The engine's hidden-mode state for this run (engine contract v1, lot 23): read by the app's presentation
/// code (Dock icon, menu bar icon, windows, close and quit) and changed by the `engine.*` socket messages.
/// Thread-safe: the presentation code is nonisolated and the socket may call from its own thread.
public final class EngineMode: Sendable {
    public static let shared = EngineMode()

    private struct State {
        var launchedHidden = false
        var terminalRequested = false
        var stopRequested = false
    }

    private let state = OSAllocatedUnfairLock(initialState: State())
    private let defaultsSuiteName: String?

    /// `suiteName` nil reads the app's own defaults (its bundle domain); tests pass a suite of their own.
    public init(defaultsSuiteName: String? = nil) {
        self.defaultsSuiteName = defaultsSuiteName
    }

    private var defaults: UserDefaults {
        defaultsSuiteName.flatMap(UserDefaults.init(suiteName:)) ?? .standard
    }

    /// Reads `--hidden` once, at launch. A visible launch shows its windows as it always did.
    public func configure(arguments: [String]) {
        let hidden = EngineVisibility.launchedHidden(arguments: arguments)
        state.withLock {
            $0.launchedHidden = hidden
            $0.terminalRequested = !hidden
        }
    }

    public var launchedHidden: Bool { state.withLock { $0.launchedHidden } }
    public var alwaysVisible: Bool { EngineVisibility.alwaysVisible(in: defaults) }
    /// Launched hidden and "Always Visible" off.
    public var isHidden: Bool { launchedHidden && !alwaysVisible }
    /// "Open the terminal" was asked and the terminal was not hidden since.
    public var terminalRequested: Bool { state.withLock { $0.terminalRequested } }
    public var stopRequested: Bool { state.withLock { $0.stopRequested } }
    /// Hidden mode with the terminal hidden on purpose (launch, close, ⌘Q): a terminal's own focus (say the shell
    /// started again after `exit`) must not bring its window back; only an explicit show does.
    public var keepsTerminalHidden: Bool { isHidden && !terminalRequested }

    public func setAlwaysVisible(_ enabled: Bool) {
        defaults.set(enabled, forKey: EngineVisibility.alwaysVisibleDefaultsKey)
    }

    public func setTerminalRequested(_ requested: Bool) {
        state.withLock { $0.terminalRequested = requested }
    }

    public func requestStop() {
        state.withLock { $0.stopRequested = true }
    }

    /// The rule for the current state, with upstream's own menu bar settings.
    public func visibility(upstreamMenuBarOnly: Bool, upstreamShowsMenuBarExtra: Bool) -> EngineVisibility {
        EngineVisibility(
            launchedHidden: launchedHidden,
            alwaysVisible: alwaysVisible,
            terminalShown: terminalRequested,
            upstreamMenuBarOnly: upstreamMenuBarOnly,
            upstreamShowsMenuBarExtra: upstreamShowsMenuBarExtra
        )
    }
}
