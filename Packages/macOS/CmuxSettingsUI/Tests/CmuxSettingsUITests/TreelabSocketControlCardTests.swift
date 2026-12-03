import CmuxSettings
import Foundation
import Testing
@testable import CmuxSettingsUI

/// Treelab's Automation settings offer only the socket mode the engine applies (`cmuxOnly`,
/// or what a configuration profile forces) and say why; upstream cmux keeps its five modes.
@Suite("Treelab socket control card")
struct TreelabSocketControlCardTests {
    private func content(
        bundleIdentifier: String,
        userMode: SocketControlMode,
        environment: [String: String] = [:],
        forcing forced: String? = nil
    ) throws -> SocketControlCardContent {
        let suiteName = "TreelabSocketControlCardTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        defaults.set(userMode.rawValue, forKey: SocketControlSettings.appStorageKey)
        let policy = ManagedDevicePolicy(
            defaults: defaults,
            releaseDomainDefaults: nil,
            forcedObject: { _, key in
                key == ManagedDevicePolicyKey.socketControlMode.rawValue ? forced : nil
            }
        )
        let resolution = SocketControlPolicyResolver(
            defaults: defaults,
            environment: environment,
            bundleIdentifier: bundleIdentifier,
            managedPolicy: policy
        ).resolve()
        return SocketControlCardContent(resolution: resolution, userMode: userMode, environment: environment)
    }

    @Test(arguments: [SocketControlMode.off, .cmuxOnly, .automation, .password, .allowAll])
    func treelabOffersOnlyTheAppliedMode(_ stored: SocketControlMode) throws {
        let card = try content(
            bundleIdentifier: "sh.treelab.app",
            userMode: stored,
            environment: ["CMUX_SOCKET_MODE": "allowAll"]
        )
        #expect(card.effectiveMode == .cmuxOnly)
        #expect(card.choices == [.cmuxOnly])
        #expect(!card.isPickerEnabled)
        #expect(card.showsFrozenNote)
        #expect(!card.showsModesNote)
        #expect(!card.showsOverridesNote)
        #expect(!card.showsPasswordRow)
        #expect(!card.showsOpenAccessWarning)
        // The one mode shown is the card's only content: its whole name stays readable in every
        // language (French "Processus Treelab uniquement" is wider than the section's column).
        #expect(card.sizesPickerToItsLabel)
    }

    /// A profile owns the mode: its note alone says why, never the frozen note (which would
    /// claim that commands are accepted while the profile may turn the socket off).
    @Test(arguments: [SocketControlMode.off, .cmuxOnly])
    func treelabUnderAProfileOffersOnlyTheForcedMode(_ forced: SocketControlMode) throws {
        let card = try content(
            bundleIdentifier: "sh.treelab.app",
            userMode: .allowAll,
            environment: ["CMUX_SOCKET_ENABLE": "1", "CMUX_SOCKET_MODE": "allowAll"],
            forcing: forced.rawValue
        )
        #expect(card.effectiveMode == forced)
        #expect(card.choices == [forced])
        #expect(!card.isPickerEnabled)
        #expect(card.showsManagedNote)
        #expect(!card.showsFrozenNote)
        #expect(!card.showsModesNote)
        #expect(!card.showsOverridesNote)
        #expect(!card.showsPasswordRow)
        #expect(!card.showsOpenAccessWarning)
        #expect(card.sizesPickerToItsLabel)
    }

    @Test func upstreamKeepsItsFiveModesAndNotes() throws {
        let card = try content(bundleIdentifier: "com.cmuxterm.app", userMode: .automation)
        #expect(card.effectiveMode == .automation)
        #expect(card.choices == [.off, .cmuxOnly, .automation, .password, .allowAll])
        #expect(card.isPickerEnabled)
        #expect(card.showsModesNote)
        #expect(card.showsOverridesNote)
        #expect(!card.showsFrozenNote)
        #expect(!card.showsManagedNote)
        #expect(!card.sizesPickerToItsLabel)
    }

    /// Under a profile, upstream cmux keeps its five modes listed (picker disabled) in the
    /// section's control column: only a build that freezes its mode sizes the picker to its label.
    @Test func upstreamUnderAProfileKeepsItsColumn() throws {
        let card = try content(bundleIdentifier: "com.cmuxterm.app", userMode: .automation, forcing: "cmuxOnly")
        #expect(card.effectiveMode == .cmuxOnly)
        #expect(card.choices == SocketControlMode.uiCases)
        #expect(!card.isPickerEnabled)
        #expect(card.showsManagedNote)
        #expect(!card.sizesPickerToItsLabel)
    }

    @Test func upstreamStillShowsThePasswordRowAndTheOpenAccessWarning() throws {
        #expect(try content(bundleIdentifier: "com.cmuxterm.app", userMode: .password).showsPasswordRow)
        #expect(try content(bundleIdentifier: "com.cmuxterm.app", userMode: .allowAll).showsOpenAccessWarning)
    }
}
