import Foundation
import Testing
@testable import CmuxRemoteWorkspace

/// Treelab engine contract v1 (lot 23, reglages-caches lot 01): the `engine.*` methods hide, show or stop the whole engine.
/// Only the Mac itself (the private Treelab app, through the local socket) may send them; a remote
/// relay session must never reach them, at either gate.
@Suite("Remote relay denies the Treelab engine methods")
struct RemoteRelayEngineModePolicyTests {
    private static let engineMethods = [
        "engine.status",
        "engine.open_terminal",
        "engine.open_settings", // reglages-caches lot 01
        "engine.set_always_visible",
        "engine.stop",
    ]

    @Test("the relay-side filter refuses every engine method", arguments: engineMethods)
    func relayFilterDenies(method: String) throws {
        let line = try JSONSerialization.data(withJSONObject: [
            "id": 1,
            "method": method,
            "params": ["enabled": true],
        ])
        #expect(RemoteRelayCommandPolicy().evaluate(
            commandLine: line, workspaceAliases: [:], surfaceAliases: [:]
        ) == .deny(reason: "method '\(method)' is not permitted through a remote relay"))
    }

    @Test("the app-side gate refuses every engine method", arguments: engineMethods)
    func appGateDenies(method: String) {
        let workspace = UUID()
        #expect(RemoteRelayAuthorizationPolicy().validate(
            method: method,
            parameters: ["workspace_id": workspace.uuidString, "enabled": false],
            ownerWorkspaceID: workspace,
            surfaceIDs: []
        ) == .denied(code: "remote_relay_method_denied", message: "Relay method is not permitted"))
    }

    @Test("capability discovery never offers an engine method to a relay session")
    func capabilitiesHideEngineMethods() {
        #expect(RemoteRelayCommandPolicy().permittedMethods(from: Self.engineMethods + ["system.ping"]) == ["system.ping"])
    }
}
