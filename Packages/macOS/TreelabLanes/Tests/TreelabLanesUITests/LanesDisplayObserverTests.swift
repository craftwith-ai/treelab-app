import AppKit
import Foundation
import Testing
@testable import TreelabLanes
@testable import TreelabLanesUI

/// Lot 01 of lane panneau-sobre: the panel pauses and comes back with AppKit's own notifications.
@Suite("The lanes panel follows AppKit: paused off screen, back when shown")
@MainActor
struct LanesDisplayObserverTests {
    typealias Window = LanesDisplayRule.Window
    static let shown = Window(showsLanes: true, onScreen: true, miniaturized: false, occlusionVisible: true)

    /// What the fake app shows now, changed by the test before it posts a notification.
    @MainActor
    final class FakeApp {
        var appHidden = false
        var windows: [Window] = [LanesDisplayObserverTests.shown]
    }

    /// Waits for `condition`, checking every 20 ms, at most 3 seconds.
    func eventually(_ condition: () async -> Bool) async -> Bool {
        let deadline = ContinuousClock.now + .seconds(3)
        while ContinuousClock.now < deadline {
            if await condition() { return true }
            try? await Task.sleep(for: .milliseconds(20))
        }
        return await condition()
    }

    @Test("hidden app, minimized window, sleeping screens or session switched away pause the panel; each way back resumes it")
    func followsAppKit() async throws {
        let center = NotificationCenter()
        let workspace = NotificationCenter()
        let app = FakeApp()
        let service = LanesService(reader: SnapshotFolderReader(folder: URL(fileURLWithPath: "/nonexistent-treelab-lanes")),
                                   runner: nil, readerPID: 1, files: FSEventsFileWatcher(), entries: KernelDirectoryWatcher(),
                                   exits: KernelProcessExitWatcher())
        let observer = LanesDisplayObserver(model: LanesModel(service: service), center: center, workspaceCenter: workspace) {
            LanesDisplayObserver.Scene(appHidden: app.appHidden, windows: app.windows)
        }
        observer.start()
        #expect(await service.displayed)

        func expect(_ shown: Bool, after post: () -> Void) async {
            post()
            #expect(await eventually { await service.displayed == shown }, "displayed should be \(shown)")
        }
        await expect(false) { workspace.post(name: NSWorkspace.screensDidSleepNotification, object: nil) }
        await expect(true) { workspace.post(name: NSWorkspace.screensDidWakeNotification, object: nil) }
        await expect(false) { workspace.post(name: NSWorkspace.sessionDidResignActiveNotification, object: nil) }
        await expect(true) { workspace.post(name: NSWorkspace.sessionDidBecomeActiveNotification, object: nil) }
        await expect(false) { app.appHidden = true; center.post(name: NSApplication.didHideNotification, object: nil) }
        await expect(true) { app.appHidden = false; center.post(name: NSApplication.didUnhideNotification, object: nil) }
        var mini = Self.shown
        mini.miniaturized = true
        await expect(false) { app.windows = [mini]; center.post(name: NSWindow.didMiniaturizeNotification, object: nil) }
        await expect(true) { app.windows = [Self.shown]; center.post(name: NSWindow.didDeminiaturizeNotification, object: nil) }
        await expect(false) { app.windows = []; center.post(name: NSWindow.willCloseNotification, object: nil) }
        await expect(true) { app.windows = [Self.shown]; center.post(name: NSWindow.didBecomeMainNotification, object: nil) }
        var covered = Self.shown
        covered.occlusionVisible = false
        await expect(false) { app.windows = [covered]; center.post(name: NSWindow.didChangeOcclusionStateNotification, object: nil) }
        await expect(true) { app.windows = [Self.shown]; center.post(name: NSApplication.didBecomeActiveNotification, object: nil) }
    }
}
