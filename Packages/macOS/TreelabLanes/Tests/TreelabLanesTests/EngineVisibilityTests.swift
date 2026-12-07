import Foundation
import Testing

@testable import TreelabLanes

@Suite("Hidden mode of the engine (lot 23)")
struct EngineVisibilityTests {
    @Test("only an exact --hidden argument after the program path asks for a hidden launch")
    func hiddenArgument() {
        #expect(EngineVisibility.launchedHidden(arguments: ["/A/Treelab.app/Contents/MacOS/Treelab", "--hidden"]))
        #expect(EngineVisibility.launchedHidden(arguments: ["/A/Treelab", "-NSQuitAlwaysKeepsWindows", "NO", "--hidden"]))
        #expect(!EngineVisibility.launchedHidden(arguments: ["/A/Treelab"]))
        #expect(!EngineVisibility.launchedHidden(arguments: []))
        #expect(!EngineVisibility.launchedHidden(arguments: ["/A/Treelab", "--hiddenx"]))
        #expect(!EngineVisibility.launchedHidden(arguments: ["/A/Treelab", "-hidden"]))
        #expect(!EngineVisibility.launchedHidden(arguments: ["--hidden"]), "the program path itself is not an argument")
    }

    @Test("--hidden is not an open intent: a hidden launch or relaunch still restores the last session (relance-signature lot 01)")
    func hiddenIsNotAnOpenIntent() {
        #expect(EngineVisibility.openIntentArguments(["/A/Treelab", "--hidden"]).isEmpty)
        #expect(EngineVisibility.openIntentArguments(["/A/Treelab", "-psn_0_12345", "--hidden"]).isEmpty)
        #expect(EngineVisibility.openIntentArguments(["/A/Treelab"]).isEmpty)
        #expect(EngineVisibility.openIntentArguments([]).isEmpty)
        #expect(EngineVisibility.openIntentArguments(["/A/Treelab", "/tmp/folder", "--hidden"]) == ["/tmp/folder"])
        #expect(
            EngineVisibility.openIntentArguments(["/A/Treelab", "-NSQuitAlwaysKeepsWindows", "NO"])
                == ["-NSQuitAlwaysKeepsWindows", "NO"],
            "upstream's own rule is kept for every other argument"
        )
        #expect(EngineVisibility.openIntentArguments(["/A/Treelab", "--hiddenx"]) == ["--hiddenx"])
    }

    @Test(
        "hidden with no terminal shown, the engine never asks a modal question after a death (relance-signature lot 01)",
        arguments: 0..<8
    )
    func agentRecoveryQuestion(bits: Int) {
        let launchedHidden = bits & 1 != 0, alwaysVisible = bits & 2 != 0, terminalShown = bits & 4 != 0
        let visibility = EngineVisibility(
            launchedHidden: launchedHidden, alwaysVisible: alwaysVisible, terminalShown: terminalShown
        )
        let silent = launchedHidden && !alwaysVisible && !terminalShown
        #expect(visibility.asksBeforeRecoveringAgents == !silent, "bits \(bits)")
    }

    @Test("the always-visible setting is off unless stored as true")
    func alwaysVisibleSetting() throws {
        let suite = "EngineVisibilityTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        #expect(!EngineVisibility.alwaysVisible(in: defaults))
        defaults.set(true, forKey: EngineVisibility.alwaysVisibleDefaultsKey)
        #expect(EngineVisibility.alwaysVisible(in: defaults))
        defaults.set(false, forKey: EngineVisibility.alwaysVisibleDefaultsKey)
        #expect(!EngineVisibility.alwaysVisible(in: defaults))
        #expect(EngineVisibility.alwaysVisibleDefaultsKey == "treelabEngineAlwaysVisible")
    }

    /// Every combination of the inputs, against the rules decided by Alex (2026-11-30, then 2026-12-01: « on ne doit
    /// voir dans le dock qu'une seule application, celle qui donne accès au front »), written here independently of the
    /// type: hidden = launched hidden and not always visible; hidden shows no menu bar icon and **never** a Dock icon,
    /// terminal shown or not; with nothing asked on screen it leaves macOS's "hidden app" state without coming forward;
    /// closing the last main window hides it (another window, say a second one opened by ⌘N, closes as upstream closes
    /// it); otherwise upstream's behavior is untouched (Dock icon unless "menu bar only", menu bar icon per upstream).
    @Test("every input combination follows the decided rules", arguments: 0..<32)
    func table(_ index: Int) {
        let launchedHidden = index & 1 != 0
        let alwaysVisible = index & 2 != 0
        let terminalShown = index & 4 != 0
        let menuBarOnly = index & 8 != 0
        let showsMenuBarExtra = index & 16 != 0
        let visibility = EngineVisibility(
            launchedHidden: launchedHidden,
            alwaysVisible: alwaysVisible,
            terminalShown: terminalShown,
            upstreamMenuBarOnly: menuBarOnly,
            upstreamShowsMenuBarExtra: showsMenuBarExtra
        )
        let hidden = launchedHidden && !alwaysVisible
        #expect(visibility.mode == (hidden ? .hidden : .visible))
        if hidden {
            #expect(!visibility.showsDockIcon, "hidden: only the private app is in the Dock")
            #expect(visibility.unhidesWithoutActivation == !terminalShown)
            #expect(!visibility.showsMenuBarIcon)
            #expect(visibility.closeHidesTerminal(isLastMainWindow: true))
        } else {
            #expect(visibility.showsDockIcon == !menuBarOnly)
            #expect(!visibility.unhidesWithoutActivation, "visible: macOS's hide (⌘H) is the person's")
            #expect(visibility.showsMenuBarIcon == (menuBarOnly || showsMenuBarExtra))
            #expect(!visibility.closeHidesTerminal(isLastMainWindow: true))
        }
        #expect(!visibility.closeHidesTerminal(isLastMainWindow: false), "another window closes as upstream closes it")
    }

    @Test("in hidden mode ⌘Q hides every window; a stop message or the end of the macOS session quits")
    func quitDecision() {
        let hidden = EngineVisibility(launchedHidden: true, alwaysVisible: false, terminalShown: true)
        #expect(hidden.quitDecision(stopRequested: false, sessionEnding: false) == .hideWindows)
        let settingsOnly = EngineVisibility(launchedHidden: true, alwaysVisible: false, terminalShown: false)
        #expect(settingsOnly.quitDecision(stopRequested: false, sessionEnding: false) == .hideWindows)
        #expect(hidden.quitDecision(stopRequested: true, sessionEnding: false) == .quit)
        #expect(hidden.quitDecision(stopRequested: false, sessionEnding: true) == .quit)

        let visible = EngineVisibility(launchedHidden: true, alwaysVisible: true, terminalShown: true)
        #expect(visible.quitDecision(stopRequested: false, sessionEnding: false) == .quit)
        let normal = EngineVisibility(launchedHidden: false, alwaysVisible: false, terminalShown: false)
        #expect(normal.quitDecision(stopRequested: false, sessionEnding: false) == .quit)
    }

    /// Hidden mode: the windows that count as "on screen for a person" besides the terminal's, for ⌘Q (they all go off
    /// screen) and for giving the front back when the last one closes. Only a titled window at the normal level counts:
    /// the browser's prewarm window (borderless, transparent), panels, sheets and child windows do not.
    @Test("a window a person sees is titled, at the normal level, not a panel, not attached, not transparent",
          arguments: 0..<32)
    func personWindow(_ index: Int) {
        let traits = EngineVisibility.WindowTraits(
            titled: index & 1 != 0,
            normalLevel: index & 2 != 0,
            panel: index & 4 != 0,
            attached: index & 8 != 0,
            transparent: index & 16 != 0
        )
        #expect(EngineVisibility.isPersonWindow(traits) == (index == 0b00011))
    }

    /// A second `open` of a running engine reaches it as a reopen. Hidden with no terminal shown, a reopen that leaves
    /// the app in the background (the private app's `open -g -j … --hidden` again) keeps it hidden; one that brought it
    /// to the front (the person opening Treelab.app in the Finder) opens the terminal. Otherwise upstream decides.
    /// With another of its windows on screen (the settings opened by `engine.open_settings`), the engine may already be
    /// in front before the reopen: being active then says nothing, and the terminal stays as it was (reglages-caches 01).
    @Test("a reopen keeps the hidden engine hidden unless it brought the app to the front", arguments: 0..<32)
    func reopen(_ index: Int) {
        let launchedHidden = index & 1 != 0
        let alwaysVisible = index & 2 != 0
        let terminalShown = index & 4 != 0
        let appActive = index & 8 != 0
        let otherWindowShown = index & 16 != 0
        let visibility = EngineVisibility(
            launchedHidden: launchedHidden,
            alwaysVisible: alwaysVisible,
            terminalShown: terminalShown
        )
        let expected: EngineVisibility.ReopenAction
        if launchedHidden, !alwaysVisible, !terminalShown {
            expected = appActive && !otherWindowShown ? .showTerminal : .stayHidden
        } else {
            expected = .upstream
        }
        #expect(visibility.reopenAction(appActive: appActive, otherWindowShown: otherWindowShown) == expected)
    }

    @Test("the run's state: hidden launch, always visible from the defaults, terminal asked, stop asked")
    func modeState() throws {
        let suite = "EngineModeTests.\(UUID().uuidString)"
        defer { UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite) }
        let mode = EngineMode(defaultsSuiteName: suite)
        mode.configure(arguments: ["/A/Treelab", "--hidden"])
        #expect(mode.launchedHidden && mode.isHidden)
        #expect(!mode.terminalRequested, "a hidden launch shows no terminal")
        #expect(!mode.visibility(upstreamMenuBarOnly: false, upstreamShowsMenuBarExtra: true).showsDockIcon)

        #expect(mode.keepsTerminalHidden, "hidden on purpose: a terminal's own focus must not bring the window back")

        mode.setTerminalRequested(true)
        #expect(!mode.visibility(upstreamMenuBarOnly: false, upstreamShowsMenuBarExtra: true).showsDockIcon,
                "hidden: the terminal on screen brings no Dock icon either")
        #expect(!mode.visibility(upstreamMenuBarOnly: false, upstreamShowsMenuBarExtra: true).unhidesWithoutActivation)
        #expect(!mode.keepsTerminalHidden)

        mode.setTerminalRequested(false)
        mode.setAlwaysVisible(true)
        #expect(mode.alwaysVisible && !mode.isHidden)
        #expect(!mode.keepsTerminalHidden, "always visible: the ordinary app")
        #expect(UserDefaults(suiteName: suite)?.bool(forKey: "treelabEngineAlwaysVisible") == true)
        mode.setAlwaysVisible(false)
        #expect(mode.isHidden)

        #expect(!mode.stopRequested)
        mode.requestStop()
        #expect(mode.stopRequested)

        let visible = EngineMode(defaultsSuiteName: suite)
        visible.configure(arguments: ["/A/Treelab"])
        #expect(!visible.isHidden && visible.terminalRequested, "a visible launch keeps today's windows")
        visible.setTerminalRequested(false)
        #expect(!visible.keepsTerminalHidden, "a visible launch never holds a window back")
    }

    @Test("the status answer is stable JSON with snake_case keys and contract 1")
    func statusJSON() throws {
        let status = EngineStatus(
            mode: .hidden, launchedHidden: true, alwaysVisible: false, terminalShown: false,
            dockIcon: false, menuBarIcon: false, pid: 4242
        )
        let text = try #require(String(data: status.jsonData(), encoding: .utf8))
        #expect(text == #"{"always_visible":false,"contract":1,"dock_icon":false,"launched_hidden":true,"menu_bar_icon":false,"mode":"hidden","pid":4242,"terminal_shown":false}"#)
        let decoded = try JSONDecoder().decode(EngineStatus.self, from: status.jsonData())
        #expect(decoded == status)
    }

    /// The socket answers with `EngineStatus.dictionary`: same keys and values as the JSON, booleans kept as booleans.
    @Test("the socket's status dictionary carries the same fields as the JSON")
    func statusDictionary() {
        let status = EngineStatus(
            mode: .visible, launchedHidden: true, alwaysVisible: true, terminalShown: true,
            dockIcon: true, menuBarIcon: false, pid: 7
        )
        let dictionary = status.dictionary
        #expect(Set(dictionary.keys) == [
            "always_visible", "contract", "dock_icon", "launched_hidden", "menu_bar_icon", "mode", "pid", "terminal_shown",
        ])
        #expect(dictionary["contract"] as? Int == 1)
        #expect(dictionary["mode"] as? String == "visible")
        #expect(dictionary["launched_hidden"] as? Bool == true)
        #expect(dictionary["always_visible"] as? Bool == true)
        #expect(dictionary["terminal_shown"] as? Bool == true)
        #expect(dictionary["dock_icon"] as? Bool == true)
        #expect(dictionary["menu_bar_icon"] as? Bool == false)
        #expect(dictionary["pid"] as? Int == 7)
        let roundTrip = try? JSONSerialization.data(withJSONObject: dictionary, options: [.sortedKeys])
        #expect(roundTrip == status.jsonData())
    }
}

/// panneau-sobre lot 03 (Alex, 2026-12-06: « lancé en arrière-plan, le moteur y reste »): the window the launch creates
/// never forces the front. Launched without `--hidden`, it then asks for it cooperatively (Alex, 2026-12-07, « Demande
/// polie »): macOS grants it to a person's double-click or the Dock, not to `open -g` nor to a script's `open`.
@Suite("How a new main window comes on screen (panneau-sobre lot 03)")
struct EngineVisibilityArrivalTests {
    private func visible() -> EngineVisibility {
        EngineVisibility(launchedHidden: false, alwaysVisible: false, terminalShown: true)
    }

    @Test("launched without --hidden (a double-click, open, open -g), the launch's window becomes key, then asks the front cooperatively")
    func launchWindowAsksTheFrontCooperatively() {
        #expect(
            visible().windowArrival(activationAsked: true, activationSuppressed: false, atLaunch: true)
                == .becomesKeyThenAsksFront
        )
    }

    @Test("launched with --hidden by the private app (Always Visible, or the terminal asked), the launch's window asks nothing")
    func privateAppLaunchAsksNothing() {
        for (alwaysVisible, terminalShown) in [(true, false), (true, true), (false, true)] {
            let visibility = EngineVisibility(launchedHidden: true, alwaysVisible: alwaysVisible, terminalShown: terminalShown)
            #expect(
                visibility.windowArrival(activationAsked: true, activationSuppressed: false, atLaunch: true)
                    == .becomesKeyWithoutFront,
                "alwaysVisible \(alwaysVisible) terminalShown \(terminalShown)"
            )
        }
    }

    @Test("after the launch, a window asked by a gesture (⌘N, the menu bar) still comes forward")
    func gestureWindowComesForward() {
        #expect(
            visible().windowArrival(activationAsked: true, activationSuppressed: false, atLaunch: false) == .comesForward
        )
    }

    @Test("a creation without focus intent is only ordered front, at launch or after")
    func quietCreationOrdersFront() {
        for atLaunch in [false, true] {
            #expect(visible().windowArrival(activationAsked: false, activationSuppressed: false, atLaunch: atLaunch) == .ordersFront)
            #expect(visible().windowArrival(activationAsked: true, activationSuppressed: true, atLaunch: atLaunch) == .ordersFront)
        }
    }

    @Test("launched by the private app with Always Visible on, the launch leaves -j's hidden state; otherwise it does not")
    func alwaysVisibleLaunchUnhides() {
        #expect(EngineVisibility(launchedHidden: true, alwaysVisible: true, terminalShown: false).launchUnhidesWithoutActivation)
        #expect(!EngineVisibility(launchedHidden: true, alwaysVisible: false, terminalShown: false).launchUnhidesWithoutActivation)
        #expect(!EngineVisibility(launchedHidden: false, alwaysVisible: false, terminalShown: true).launchUnhidesWithoutActivation)
        for bits in 0..<8 {
            let launchedHidden = bits & 1 != 0, alwaysVisible = bits & 2 != 0, terminalShown = bits & 4 != 0
            let visibility = EngineVisibility(
                launchedHidden: launchedHidden, alwaysVisible: alwaysVisible, terminalShown: terminalShown
            )
            #expect(visibility.launchUnhidesWithoutActivation == (launchedHidden && alwaysVisible), "bits \(bits)")
        }
    }

    @Test("every combination: hidden without terminal stays off screen, quiet orders front, only a launch without --hidden asks cooperatively", arguments: 0..<64)
    func everyCombination(bits: Int) {
        let launchedHidden = bits & 1 != 0, alwaysVisible = bits & 2 != 0, terminalShown = bits & 4 != 0
        let asked = bits & 8 != 0, suppressed = bits & 16 != 0, atLaunch = bits & 32 != 0
        let visibility = EngineVisibility(
            launchedHidden: launchedHidden, alwaysVisible: alwaysVisible, terminalShown: terminalShown
        )
        let expected: EngineVisibility.WindowArrival
        if launchedHidden, !alwaysVisible, !terminalShown {
            expected = .staysOffScreen
        } else if !asked || suppressed {
            expected = .ordersFront
        } else if atLaunch {
            expected = launchedHidden ? .becomesKeyWithoutFront : .becomesKeyThenAsksFront
        } else {
            expected = .comesForward
        }
        #expect(
            visibility.windowArrival(activationAsked: asked, activationSuppressed: suppressed, atLaunch: atLaunch)
                == expected,
            "bits \(bits)"
        )
    }
}
