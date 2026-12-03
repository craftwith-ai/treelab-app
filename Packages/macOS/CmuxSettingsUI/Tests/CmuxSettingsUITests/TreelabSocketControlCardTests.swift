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
    }

    @Test func treelabUnderAProfileForcingOffOffersOnlyOff() throws {
        let card = try content(
            bundleIdentifier: "sh.treelab.app",
            userMode: .cmuxOnly,
            forcing: SocketControlMode.off.rawValue
        )
        #expect(card.effectiveMode == .off)
        #expect(card.choices == [.off])
        #expect(!card.isPickerEnabled)
        #expect(card.showsManagedNote)
        #expect(!card.showsModesNote)
        #expect(!card.showsOverridesNote)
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
    }

    @Test func upstreamStillShowsThePasswordRowAndTheOpenAccessWarning() throws {
        #expect(try content(bundleIdentifier: "com.cmuxterm.app", userMode: .password).showsPasswordRow)
        #expect(try content(bundleIdentifier: "com.cmuxterm.app", userMode: .allowAll).showsOpenAccessWarning)
    }
}
