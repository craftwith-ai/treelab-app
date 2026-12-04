import CmuxSettings
import Foundation

/// What the Automation section's socket card shows for a resolved socket policy: the mode it
/// displays, the modes its picker offers and which notes and rows appear. Pure, so the card's
/// choices are testable without a view.
struct SocketControlCardContent: Equatable {
    /// The mode the picker displays.
    let effectiveMode: SocketControlMode
    /// The modes the picker offers, in order.
    let choices: [SocketControlMode]
    /// Whether the user can pick another mode.
    let isPickerEnabled: Bool
    /// Whether the "managed by your organization" note appears.
    let showsManagedNote: Bool
    /// Whether the note describing every mode appears.
    let showsModesNote: Bool
    /// Whether the note saying this build applies one mode only appears.
    let showsFrozenNote: Bool
    /// Whether the note naming the environment overrides appears.
    let showsOverridesNote: Bool
    /// Whether the picker takes its label's width instead of the section's control column.
    let sizesPickerToItsLabel: Bool

    /// Whether the socket password row appears.
    var showsPasswordRow: Bool { effectiveMode == .password }
    /// Whether the open-access warning appears.
    var showsOpenAccessWarning: Bool { effectiveMode == .allowAll }

    /// - Parameters:
    ///   - resolution: The resolved socket policy.
    ///   - userMode: The mode stored in the user's settings (the picker's live value).
    ///   - environment: The process environment, for the unmanaged overrides.
    init(
        resolution: SocketControlPolicyResolution,
        userMode: SocketControlMode,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) {
        let isManaged = resolution.isManaged
        let isFrozen = resolution.freezesMode
        effectiveMode = isManaged || isFrozen
            ? resolution.mode
            : SocketControlSettings.effectiveMode(userMode: userMode, environment: environment)
        // A build that freezes its mode offers only the mode it applies (cmuxOnly, or what a
        // profile forces): no other mode, password or open access to pick, no override to name.
        choices = isFrozen ? [effectiveMode] : SocketControlMode.uiCases
        isPickerEnabled = !isManaged && !isFrozen
        showsManagedNote = isManaged
        showsModesNote = !isFrozen
        showsFrozenNote = isFrozen && !isManaged
        showsOverridesNote = !isFrozen
        // Its one mode is then the card's only content: its whole name must stay readable, and
        // some languages name it wider than the section's control column.
        sizesPickerToItsLabel = isFrozen
    }
}
