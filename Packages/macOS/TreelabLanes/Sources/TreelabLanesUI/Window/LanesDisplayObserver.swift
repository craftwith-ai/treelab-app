public import AppKit
public import TreelabLanes

/// Tells the lanes model when its panel is on screen (``LanesDisplayRule``), from AppKit's own notifications: the app
/// hidden or shown, a window covered or uncovered, closed, sent to the Dock or back, the screens asleep or awake, the
/// macOS session switched away or back. No timer: the windows are read only when one of these happens.
///
/// ```swift
/// let display = LanesDisplayObserver(model: lanes) { window in isMainTerminalWindow(window) }
/// display.start()
/// ```
@MainActor
public final class LanesDisplayObserver {
    private let model: LanesModel
    private let showsLanes: @MainActor (NSWindow) -> Bool
    private var tasks: [Task<Void, Never>] = []
    private var screensAsleep = false
    private var sessionActive = true

    /// Creates the observer.
    /// - Parameters:
    ///   - model: the lanes model told about the panel.
    ///   - showsLanes: whether a window shows the lanes (the app's main windows).
    public init(model: LanesModel, showsLanes: @escaping @MainActor (NSWindow) -> Bool) {
        self.model = model
        self.showsLanes = showsLanes
    }

    deinit {
        tasks.forEach { $0.cancel() }
    }

    /// Starts following AppKit and tells the model the panel's state now. Calling it again does nothing.
    public func start() {
        guard tasks.isEmpty else { return }
        let app = NotificationCenter.default
        let names: [Notification.Name] = [
            NSApplication.didHideNotification, NSApplication.didUnhideNotification,
            NSApplication.didChangeOcclusionStateNotification,
            NSWindow.didChangeOcclusionStateNotification, NSWindow.willCloseNotification,
            NSWindow.didMiniaturizeNotification, NSWindow.didDeminiaturizeNotification,
        ]
        for name in names { observe(app, name) { _ in } }
        let workspace = NSWorkspace.shared.notificationCenter
        observe(workspace, NSWorkspace.screensDidSleepNotification) { $0.screensAsleep = true }
        observe(workspace, NSWorkspace.screensDidWakeNotification) { $0.screensAsleep = false }
        observe(workspace, NSWorkspace.sessionDidResignActiveNotification) { $0.sessionActive = false }
        observe(workspace, NSWorkspace.sessionDidBecomeActiveNotification) { $0.sessionActive = true }
        update()
    }

    private func observe(
        _ center: NotificationCenter,
        _ name: Notification.Name,
        _ change: @escaping @MainActor (LanesDisplayObserver) -> Void
    ) {
        tasks.append(Task { @MainActor [weak self] in
            for await _ in center.notifications(named: name) {
                guard let self else { return }
                change(self)
                self.update()
            }
        })
    }

    /// Reads the app's windows and tells the model whether the panel is on screen.
    private func update() {
        let windows = NSApp.windows.map { window in
            LanesDisplayRule.Window(
                showsLanes: showsLanes(window),
                onScreen: window.isVisible,
                miniaturized: window.isMiniaturized,
                occlusionVisible: window.occlusionState.contains(.visible)
            )
        }
        model.setDisplayed(LanesDisplayRule.isDisplayed(
            appHidden: NSApp.isHidden, screensAsleep: screensAsleep, sessionActive: sessionActive, windows: windows
        ))
    }
}
