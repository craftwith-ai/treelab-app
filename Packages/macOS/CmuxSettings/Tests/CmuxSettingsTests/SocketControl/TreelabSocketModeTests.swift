import Foundation
import Testing

import CmuxSettings

/// Treelab's engine is driven by its private app in `cmuxOnly` mode, and only in that mode:
/// no environment variable, stored preference or `cmux.json` key (imported into the
/// preferences) widens its control socket. A configuration profile can still force
/// `cmuxOnly` or `off`. Upstream cmux keeps every mode and every override.
@Suite struct TreelabSocketModeTests {
    private static let treelab = "sh.treelab.app"

    private func withDefaults<T>(
        _ userMode: String?,
        _ body: (UserDefaults) throws -> T
    ) throws -> T {
        let suiteName = "TreelabSocketModeTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        if let userMode {
            defaults.set(userMode, forKey: SocketControlSettings.appStorageKey)
        }
        return try body(defaults)
    }

    /// A policy that forces nothing, or forces `SocketControlMode` to `forced`.
    private func managedPolicy(_ defaults: UserDefaults, forcing forced: String? = nil) -> ManagedDevicePolicy {
        ManagedDevicePolicy(
            defaults: defaults,
            releaseDomainDefaults: nil,
            forcedObject: { _, key in
                key == ManagedDevicePolicyKey.socketControlMode.rawValue ? forced : nil
            }
        )
    }

    private func resolve(
        bundleIdentifier: String,
        userMode: String?,
        environment: [String: String],
        forcing forced: String? = nil
    ) throws -> SocketControlPolicyResolution {
        try withDefaults(userMode) { defaults in
            SocketControlPolicyResolver(
                defaults: defaults,
                environment: environment,
                bundleIdentifier: bundleIdentifier,
                managedPolicy: managedPolicy(defaults, forcing: forced)
            ).resolve()
        }
    }

    // MARK: - Treelab: cmuxOnly whatever asks for another mode

    @Test(arguments: [
        "automation", "password", "allowAll", "openAccess", "fullOpenAccess",
        "notifications", "full", "off", "cmuxOnly",
    ])
    func treelabIgnoresTheModeVariable(_ value: String) throws {
        let resolution = try resolve(
            bundleIdentifier: Self.treelab,
            userMode: nil,
            environment: ["CMUX_SOCKET_MODE": value]
        )
        #expect(resolution.mode == .cmuxOnly, "CMUX_SOCKET_MODE=\(value) gave \(resolution.mode)")
        #expect(resolution.source != .environment)
        #expect(!resolution.isManaged)
    }

    @Test(arguments: ["0", "1", "false", "true"])
    func treelabIgnoresTheEnableVariable(_ value: String) throws {
        for userMode in ["off", "cmuxOnly", "automation"] {
            let resolution = try resolve(
                bundleIdentifier: Self.treelab,
                userMode: userMode,
                environment: ["CMUX_SOCKET_ENABLE": value, "CMUX_SOCKET_MODE": "allowAll"]
            )
            #expect(
                resolution.mode == .cmuxOnly,
                "CMUX_SOCKET_ENABLE=\(value), preference \(userMode) gave \(resolution.mode)"
            )
            #expect(resolution.source != .environment)
        }
    }

    @Test(arguments: [
        "off", "automation", "password", "allowAll", "full", "notifications", "garbage",
    ])
    func treelabIgnoresAWiderOrOffPreference(_ stored: String) throws {
        let resolution = try resolve(
            bundleIdentifier: Self.treelab,
            userMode: stored,
            environment: [:]
        )
        #expect(resolution.mode == .cmuxOnly, "preference \(stored) gave \(resolution.mode)")
        #expect(resolution.configuredMode == SocketControlSettings.migrateMode(stored))
        #expect(!resolution.isManaged)
        #expect(resolution.mode.socketFilePermissions == 0o600)
    }

    @Test func treelabVariantsAreFrozenToo() throws {
        let resolution = try resolve(
            bundleIdentifier: Self.treelab + ".nightly",
            userMode: "allowAll",
            environment: ["CMUX_SOCKET_MODE": "allowAll"]
        )
        #expect(resolution.mode == .cmuxOnly)
    }

    @Test(arguments: [SocketControlMode.cmuxOnly, .off])
    func treelabStillAppliesAForcedProfile(_ forced: SocketControlMode) throws {
        let resolution = try resolve(
            bundleIdentifier: Self.treelab,
            userMode: "allowAll",
            environment: ["CMUX_SOCKET_ENABLE": "1", "CMUX_SOCKET_MODE": "allowAll"],
            forcing: forced.rawValue
        )
        #expect(resolution.mode == forced)
        #expect(resolution.isManaged)
        #expect(resolution.forcedValueStatus == "valid")
    }

    @Test func treelabMalformedForcedProfileStillFailsClosed() throws {
        let resolution = try resolve(
            bundleIdentifier: Self.treelab,
            userMode: nil,
            environment: [:],
            forcing: "allowAll"
        )
        #expect(resolution.mode == .off)
        #expect(resolution.forcedValueStatus == "invalid")
    }

    // MARK: - Upstream cmux keeps every mode and override

    @Test(arguments: ["com.cmuxterm.app", "com.cmuxterm.app.debug.my-tag"])
    func upstreamKeepsTheModeVariable(_ bundleIdentifier: String) throws {
        let resolution = try resolve(
            bundleIdentifier: bundleIdentifier,
            userMode: nil,
            environment: ["CMUX_SOCKET_MODE": "allowAll"]
        )
        #expect(resolution.mode == .allowAll)
        #expect(resolution.source == .environment)
    }

    @Test(arguments: ["com.cmuxterm.app", "com.cmuxterm.app.debug.my-tag"])
    func upstreamKeepsItsPreference(_ bundleIdentifier: String) throws {
        for stored in [SocketControlMode.off, .automation, .password, .allowAll] {
            let resolution = try resolve(
                bundleIdentifier: bundleIdentifier,
                userMode: stored.rawValue,
                environment: [:]
            )
            #expect(resolution.mode == stored)
            #expect(resolution.source == .userDefaults)
        }
    }
}
