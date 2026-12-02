import AppKit
import CmuxTerminalGhosttyRuntimeTestStubs
import Testing
@testable import CmuxTerminal

/// A window whose key status the test decides: test processes never activate,
/// so a real window never becomes key.
@MainActor
private final class KeyStatusWindow: NSWindow {
    var keyStatus = false
    override var isKeyWindow: Bool { keyStatus }

    init(key: Bool) {
        keyStatus = key
        super.init(
            contentRect: NSRect(x: 0, y: 0, width: 800, height: 600),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
    }
}

/// Ghostty runs a surface's display link — a redraw on every screen refresh —
/// as long as the surface is focused and visible. Ghostty's own app focuses a
/// surface only while its window is key; a Treelab launched in the background
/// had its terminal focused in a window that never was, and redrew 120 times a
/// second with nothing changing (lot-03 repos-processeur).
@MainActor
@Suite(.serialized)
struct TerminalSurfaceWindowKeyFocusTests {
    private enum SentFocus: Int32 {
        case none = -1
        case unfocused = 0
        case focused = 1
    }

    private func sentFocus() -> SentFocus? {
        SentFocus(rawValue: cmux_test_ghostty_surface_focus_last())
    }

    @Test func focusAskedInAWindowThatIsNotKeyLeavesGhosttyUnfocused() {
        let fixture = PresentedSurfaceFixture(window: KeyStatusWindow(key: false))
        defer { fixture.tearDown() }

        fixture.surface.setFocus(true)

        #expect(sentFocus() == .unfocused)
    }

    @Test func focusAskedInTheKeyWindowReachesGhostty() {
        let fixture = PresentedSurfaceFixture(window: KeyStatusWindow(key: true))
        defer { fixture.tearDown() }

        fixture.surface.setFocus(true)

        #expect(sentFocus() == .focused)
    }

    /// `setFocus(true)` again after the window became key is swallowed by its
    /// duplicate guard; the window's key transitions re-send the focus asked.
    @Test func keyTransitionsOfTheHostWindowResyncTheFocusAsked() {
        let window = KeyStatusWindow(key: false)
        let fixture = PresentedSurfaceFixture(window: window)
        defer { fixture.tearDown() }
        fixture.surface.setFocus(true)
        #expect(sentFocus() == .unfocused)

        window.keyStatus = true
        fixture.surface.syncRuntimeFocusToHostWindow()
        #expect(sentFocus() == .focused)

        window.keyStatus = false
        fixture.surface.syncRuntimeFocusToHostWindow()
        #expect(sentFocus() == .unfocused)
    }

    @Test func keyWindowSyncLeavesASurfaceThatWasNotAskedFocusUnfocused() {
        let fixture = PresentedSurfaceFixture(window: KeyStatusWindow(key: true))
        defer { fixture.tearDown() }

        fixture.surface.syncRuntimeFocusToHostWindow()

        #expect(sentFocus() == .unfocused)
    }

    @Test func surfaceWithoutAWindowKeepsTheFocusAsked() {
        let fixture = PresentedSurfaceFixture(window: KeyStatusWindow(key: false))
        defer { fixture.tearDown() }
        fixture.surface.attachedView = nil

        fixture.surface.setFocus(true)

        #expect(sentFocus() == .focused)
    }
}
