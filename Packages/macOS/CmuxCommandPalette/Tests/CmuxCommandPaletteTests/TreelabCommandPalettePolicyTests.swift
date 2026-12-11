import CmuxCommandPalette
import CmuxFoundation
import Testing

/// Treelab's palette offers no sign-in, Pro offer, update check, telemetry or Cloud-icon toggle;
/// no default-terminal nor link command; every other command stays, and cmux keeps them all.
@Suite("Treelab command palette policy")
struct TreelabCommandPalettePolicyTests {
    private static let manaflowCommands = [
        "palette.auth.signIn",
        "palette.auth.signOut",
        "palette.auth.teamPicker",
        "palette.auth.teamMembers",
        "palette.pro.upgrade",
        "palette.pro.welcomeChecklist",
        "palette.mobileConnect",
        "palette.checkForUpdates",
        "palette.attemptUpdate",
        "palette.applyUpdateIfAvailable",
        "palette.toggleSetting.sendAnonymousTelemetry",
        "palette.toggleSetting.showCloudDeviceIconsInSidebar",
    ]

    /// Commands of the doors Treelab keeps shut: default terminal, `treelab://` links.
    private static let doorCommands = [
        "palette.makeDefaultTerminal",
        "palette.copyWorkspaceLink",
        "palette.copyPaneLink",
        "palette.copySurfaceLink",
    ]

    private static let everydayCommands = [
        "palette.newTerminalTab",
        "palette.terminalSplitRight",
        "palette.openGhosttySettings",
        "palette.copyWorkspaceID",
        "palette.copyIdentifiers",
        "palette.toggleSetting.showPullRequestsInSidebar",
    ]

    @Test func treelabLeavesOutEveryManaflowCommand() {
        let policy = TreelabCommandPalettePolicy(branding: .treelab)
        for command in Self.manaflowCommands {
            #expect(!policy.allows(commandId: command), "\(command) is offered")
        }
    }

    @Test func treelabLeavesOutTheCommandsOfItsShutDoors() {
        let policy = TreelabCommandPalettePolicy(branding: .treelab)
        for command in Self.doorCommands {
            #expect(!policy.allows(commandId: command), "\(command) is offered")
        }
    }

    @Test func treelabKeepsEverydayCommands() {
        let policy = TreelabCommandPalettePolicy(branding: .treelab)
        for command in Self.everydayCommands {
            #expect(policy.allows(commandId: command), "\(command) is left out")
        }
    }

    @Test func cmuxOffersEveryCommand() {
        let policy = TreelabCommandPalettePolicy(branding: .cmux)
        for command in Self.manaflowCommands + Self.doorCommands + Self.everydayCommands {
            #expect(policy.allows(commandId: command), "\(command) is left out")
        }
    }
}
