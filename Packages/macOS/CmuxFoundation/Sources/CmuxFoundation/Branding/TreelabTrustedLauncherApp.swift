/// The code-signing identity of the launcher app a brand trusts on its control socket.
///
/// Treelab's private app launches the engine with `open` and drives it through the bundled
/// CLI and the `lab` it starts. In `cmuxOnly` mode the engine admits a peer when the peer, or
/// one of its ancestors, is this app run by the same user and accepted by
/// ``signingRequirements``.
///
/// Only a signature by ``teamIdentifier`` admits the app: any program of the same user can sign
/// itself ad hoc with ``signingIdentifier``, so an ad hoc signature is never enough.
public struct TrustedLauncherApp: Equatable, Sendable {
    /// The code-signing identifier of the app (`codesign --identifier`).
    public let signingIdentifier: String
    /// The Apple Developer team that signs the app with a Developer ID or development certificate.
    public let teamIdentifier: String

    /// Creates the identity of a trusted launcher app.
    public init(signingIdentifier: String, teamIdentifier: String) {
        self.signingIdentifier = signingIdentifier
        self.teamIdentifier = teamIdentifier
    }

    /// The code-signing requirements, in the requirement language of `codesign -R`, that admit
    /// the app: a single one, Apple's anchor, ``signingIdentifier`` and ``teamIdentifier``.
    ///
    /// Empty (nothing admitted) when an identifier holds a character outside letters, digits,
    /// `.` and `-`, so a value can never add a clause to a requirement.
    public var signingRequirements: [String] {
        guard Self.isPlainIdentifier(signingIdentifier),
              Self.isPlainIdentifier(teamIdentifier) else { return [] }
        return [
            "anchor apple generic and identifier \"\(signingIdentifier)\" and certificate leaf[subject.OU] = \"\(teamIdentifier)\"",
        ]
    }

    private static func isPlainIdentifier(_ value: String) -> Bool {
        !value.isEmpty && value.unicodeScalars.allSatisfy { scalar in
            scalar.isASCII
                && (scalar.properties.isAlphabetic || ("0"..."9").contains(scalar)
                    || scalar == "." || scalar == "-")
        }
    }
}
