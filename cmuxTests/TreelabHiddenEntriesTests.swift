import CmuxCommandPalette
import CmuxFoundation
import Testing

#if canImport(cmux_DEV)
@testable import cmux_DEV
#elseif canImport(cmux)
@testable import cmux
#endif

/// Treelab shows no entry of Manaflow's services: no account button or Pro badge in the
/// sidebar footer, and the palette leaves out the app's real sign-in, team, Pro and update
/// commands. cmux keeps them.
@Suite struct TreelabHiddenEntriesTests {
    /// No account flow in Treelab leaves the Pro status "known" and not Pro: the badge must still stay out.
    @Test func treelabFooterHasNoAccountButtonAndNoProBadge() {
        #expect(!SidebarFooterPresentationPolicy.isAccountButtonVisible(isEnabled: true, branding: .treelab))
        for known in [true, false] {
            #expect(
                !SidebarFooterPresentationPolicy.isUpgradeVisible(isProActive: false, isProStatusKnown: known, branding: .treelab),
                "Pro badge shown (status known: \(known))"
            )
        }
    }

    @Test func cmuxFooterKeepsAccountButtonAndProBadge() {
        #expect(SidebarFooterPresentationPolicy.isAccountButtonVisible(isEnabled: true, branding: .cmux))
        #expect(!SidebarFooterPresentationPolicy.isAccountButtonVisible(isEnabled: false, branding: .cmux))
        #expect(SidebarFooterPresentationPolicy.isUpgradeVisible(isProActive: false, branding: .cmux))
        #expect(!SidebarFooterPresentationPolicy.isUpgradeVisible(isProActive: true, branding: .cmux))
    }

    /// The policy names the commands the app actually registers, so a renamed command cannot
    /// slip back into Treelab's palette. Main actor: the settings-toggle table is built on the
    /// main thread in the app, and its Debug initializer overflows a background thread's stack.
    @Test @MainActor func treelabPaletteLeavesOutTheAppsAccountProAndUpdateCommands() {
        let appCommandIDs = [
            ContentView.commandPaletteAuthSignInCommandId,
            ContentView.commandPaletteAuthSignOutCommandId,
            ContentView.commandPaletteAuthTeamPickerCommandId,
            ContentView.commandPaletteAuthTeamMembersCommandId,
            ContentView.commandPaletteProUpgradeCommandId,
            ContentView.commandPaletteProWelcomeChecklistCommandId,
            ContentView.commandPaletteMobileConnectCommandId,
            ContentView.commandPaletteCheckForUpdatesCommandId,
            ContentView.commandPaletteApplyUpdateIfAvailableCommandId,
            ContentView.commandPaletteAttemptUpdateCommandId,
        ]
        let toggleIDs = ContentView.commandPaletteSettingsToggleCommandContributions().map(\.commandId)
            .filter { $0.hasSuffix(".sendAnonymousTelemetry") || $0.hasSuffix(".showCloudDeviceIconsInSidebar") }
        #expect(toggleIDs.count == 2)

        let treelab = TreelabCommandPalettePolicy(branding: .treelab)
        let cmux = TreelabCommandPalettePolicy(branding: .cmux)
        for commandID in appCommandIDs + toggleIDs {
            #expect(!treelab.allows(commandId: commandID), "\(commandID) is offered by Treelab")
            #expect(cmux.allows(commandId: commandID), "\(commandID) is left out by cmux")
        }
    }
}
