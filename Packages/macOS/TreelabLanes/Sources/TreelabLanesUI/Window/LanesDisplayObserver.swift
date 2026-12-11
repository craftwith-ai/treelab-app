public import AppKit
public import TreelabLanes

/// Tells the lanes model when its panel is on screen (``LanesDisplayRule``), from AppKit's own notifications: the app
/// hidden, shown or brought forward, a window covered or uncovered, made main, closed, sent to the Dock or back, the
/// screens asleep or awake, the macOS session switched away or back. No timer: the windows are read only when one of
/// these happens.
///
/// ```swift
/// let display = LanesDisplayObserver(model: lanes) { window in isMainTerminalWindow(window) }
/// display.start()
/// ```
@MainActor
public final class LanesDisplayObserver {
    /// What the observer reads of the app when something changes.
    struct Scene {
        var appHidden: Bool
        var windows: [LanesDisplayRule.Window]
    }

    private let model: LanesModel
    private let center: NotificationCenter
    private let workspaceCenter: NotificationCenter
    private let scene: @MainActor () -> Scene
    private var tasks: [Task<Void, Never>] = []
    private var screensAsleep = false
    private var sessionActive = true

    /// Creates the observer of this app's windows.
    /// - Parameters:
    ///   - model: the lanes model told about the panel.
    ///   - showsLanes: whether a window shows the lanes (the app's main windows).
    public convenience init(model: LanesModel, showsLanes: @escaping @MainActor (NSWindow) -> Bool) {
        self.init(model: model, center: .default, workspaceCenter: NSWorkspace.shared.notificationCenter) {
            Scene(appHidden: NSApp.isHidden, windows: NSApp.windows.map { window in
                LanesDisplayRule.Window(
                    showsLanes: showsLanes(window),
                    onScreen: window.isVisible,
                    miniaturized: window.isMiniaturized,
                    occlusionVisible: window.occlusionState.contains(.visible)
                )
            })
        }
    }

    /// Creates an observer on given notification centers and scene (tests).
    init(
        model: LanesModel,
        center: NotificationCenter,
        workspaceCenter: NotificationCenter,
        scene: @escaping @MainActor () -> Scene
    ) {
        self.model = model
        self.center = center
        self.workspaceCenter = workspaceCenter
        self.scene = scene
    }

    deinit {
        tasks.forEach { $0.cancel() }
    }

    /// Starts following AppKit and tells the model the panel's state now. Calling it again does nothing.
    public func start() {
        guard tasks.isEmpty else { return }
        let names: [Notification.Name] = [
            NSApplication.didHideNotification, NSApplication.didUnhideNotification,
            NSApplication.didBecomeActiveNotification, NSApplication.didChangeOcclusionStateNotification,
            NSWindow.didChangeOcclusionStateNotification, NSWindow.didBecomeMainNotification,
            NSWindow.willCloseNotification, NSWindow.didMiniaturizeNotification, NSWindow.didDeminiaturizeNotification,
        ]
        for name in names { observe(center, name) { _ in } }
        observe(workspaceCenter, NSWorkspace.screensDidSleepNotification) { $0.screensAsleep = true }
        observe(workspaceCenter, NSWorkspace.screensDidWakeNotification) { $0.screensAsleep = false }
        observe(workspaceCenter, NSWorkspace.sessionDidResignActiveNotification) { $0.sessionActive = false }
        observe(workspaceCenter, NSWorkspace.sessionDidBecomeActiveNotification) { $0.sessionActive = true }
        update()
    }

    private func observe(
        _ center: NotificationCenter,
        _ name: Notification.Name,
        _ change: @escaping @MainActor (LanesDisplayObserver) -> Void
    ) {
        let signals = Self.signals(center, name)
        tasks.append(Task { @MainActor [weak self] in
            for await _ in signals {
                guard let self else { return }
                change(self)
                self.update()
            }
        })
    }

    /// One `Void` per notification, the `Notification` itself left behind. Subscribed before this returns, so a change
    /// right after `start()` is heard; `notifications(named:)` in a task of its own subscribes only once that task runs.
    private nonisolated static func signals(_ center: NotificationCenter, _ name: Notification.Name) -> AsyncStream<Void> {
        AsyncStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
            // Only ever handed back to the center, whose methods may be called from any thread.
            nonisolated(unsafe) let token = center.addObserver(forName: name, object: nil, queue: nil) { _ in
                continuation.yield()
            }
            continuation.onTermination = { _ in center.removeObserver(token) }
        }
    }

    /// Reads the app and tells the model whether the panel is on screen.
    private func update() {
        let now = scene()
        model.setDisplayed(LanesDisplayRule.isDisplayed(
            appHidden: now.appHidden, screensAsleep: screensAsleep, sessionActive: sessionActive, windows: now.windows
        ))
    }
}
