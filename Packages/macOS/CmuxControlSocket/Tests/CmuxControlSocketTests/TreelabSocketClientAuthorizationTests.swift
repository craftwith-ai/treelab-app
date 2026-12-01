@testable import CmuxControlSocket
import CmuxSettings
import Foundation
import Testing

/// The `cmuxOnly` admission of Treelab's launcher app tree (access addendum of 2026-12-01).
@Suite("Socket client authorization — trusted launcher app")
struct TreelabSocketClientAuthorizationTests {
    private let authorization = SocketClientAuthorization()
    private let authority = SocketClientCapabilityAuthority(
        secret: Data(repeating: 0xA5, count: SocketClientCapabilityAuthority.secureByteCount),
        audience: "sh.treelab.test"
    )

    private func command(
        _ command: String = "ping",
        mode: SocketControlMode,
        peerProcessID: pid_t? = 4242,
        sameUser: Bool = true,
        descendant: Bool = false,
        launcher: Bool
    ) -> String? {
        authorization.authorizedCommand(
            command,
            accessMode: mode,
            peerProcessID: peerProcessID,
            peerHasSameUID: sameUser,
            capabilityAuthority: authority,
            isDescendant: { _ in descendant },
            isTrustedLauncherPeer: { _ in launcher }
        )
    }

    @Test func cmuxOnlyAdmitsSameUserPeerUnderTheLauncherApp() {
        #expect(command(mode: .cmuxOnly, launcher: true) == "ping")
    }

    @Test func cmuxOnlyStillRefusesAPeerOutsideBothTrees() {
        #expect(command(mode: .cmuxOnly, launcher: false) == nil)
    }

    @Test func cmuxOnlyRefusesALauncherPeerOfAnotherUser() {
        #expect(command(mode: .cmuxOnly, sameUser: false, launcher: true) == nil)
    }

    @Test func cmuxOnlyRefusesALauncherPeerWithoutPid() {
        #expect(command(mode: .cmuxOnly, peerProcessID: nil, launcher: true) == nil)
    }

    @Test func cmuxOnlyUnwrapsAnEnvelopeForALauncherPeerLikeForADescendant() throws {
        let capability = authority.issueCapability(
            nonce: Data(repeating: 0x5A, count: SocketClientCapabilityAuthority.secureByteCount)
        )
        let envelope = try #require(SocketClientCapabilityEnvelope(capability: capability))
        let wrapped = envelope.wrap("ping")
        #expect(command(wrapped, mode: .cmuxOnly, launcher: true)
            == command(wrapped, mode: .cmuxOnly, descendant: true, launcher: false))
    }

    @Test func cmuxOnlyAsksNoLauncherCheckForADescendant() {
        var launcherChecks = 0
        let admitted = authorization.authorizedCommand(
            "ping",
            accessMode: .cmuxOnly,
            peerProcessID: 4242,
            peerHasSameUID: true,
            capabilityAuthority: authority,
            isDescendant: { _ in true },
            isTrustedLauncherPeer: { _ in
                launcherChecks += 1
                return false
            }
        )
        #expect(admitted == "ping")
        #expect(launcherChecks == 0)
    }

    @Test func otherModesIgnoreTheLauncherApp() {
        #expect(command(mode: .off, launcher: true) == nil)
        for mode in [SocketControlMode.automation, .password] {
            #expect(command(mode: mode, sameUser: false, launcher: true) == nil)
            #expect(command(mode: mode, launcher: false) == "ping")
        }
        #expect(command(mode: .allowAll, sameUser: false, launcher: false) == "ping")
    }

    @Test func withoutALauncherPredicateCmuxOnlyKeepsUpstreamBehavior() {
        #expect(authorization.authorizedCommand(
            "ping",
            accessMode: .cmuxOnly,
            peerProcessID: 4242,
            peerHasSameUID: true,
            capabilityAuthority: authority,
            isDescendant: { _ in false }
        ) == nil)
    }
}
