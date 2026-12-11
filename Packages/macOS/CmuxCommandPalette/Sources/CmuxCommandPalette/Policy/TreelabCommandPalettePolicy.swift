public import CmuxFoundation

/// Command-palette commands a brand (Treelab) leaves out of the palette. Those of Manaflow's
/// services, when it does not offer them: sign-in and team, the Pro offer, update checks, and the
/// settings toggles for telemetry and Cloud icons. Those that open the app to other programs, when
/// it keeps these doors shut: default terminal, copied links. Their handlers stay registered.
public struct TreelabCommandPalettePolicy: Sendable {
    /// The command IDs of Manaflow's services.
    public static let manaflowServiceCommandIDs: Set<String> = [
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

    /// The command IDs that make the app open from other programs.
    public static let otherAppsCommandIDs: Set<String> = [
        "palette.makeDefaultTerminal",
        "palette.copyWorkspaceLink",
        "palette.copyPaneLink",
        "palette.copySurfaceLink",
    ]

    private let offersManaflowServices: Bool
    private let opensToOtherApps: Bool

    /// Creates the policy for `branding` (the running app's brand by default).
    public init(branding: AppBranding = .current) {
        offersManaflowServices = branding.offersManaflowServices
        opensToOtherApps = branding.opensToOtherApps
    }

    /// Whether the palette may offer the command `commandId`.
    public func allows(commandId: String) -> Bool {
        (offersManaflowServices || !Self.manaflowServiceCommandIDs.contains(commandId))
            && (opensToOtherApps || !Self.otherAppsCommandIDs.contains(commandId))
    }
}
