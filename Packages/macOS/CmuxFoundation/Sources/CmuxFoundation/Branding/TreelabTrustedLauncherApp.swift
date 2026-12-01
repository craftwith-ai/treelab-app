/// The code-signing identity of the launcher app a brand trusts on its control socket.
///
/// Treelab's private app launches the engine with `open` and drives it through the bundled
/// CLI and the `lab` it starts. In `cmuxOnly` mode the engine admits a peer when the peer, or
/// one of its ancestors, is this app run by the same user and accepted by one of
/// ``signingRequirements``.
public struct TrustedLauncherApp: Equatable, Sendable {
    /// The code-signing identifier of the app (`codesign --identifier`).
    public let signingIdentifier: String
    /// The Apple Developer team that signs the app with a Developer ID or development certificate.
    public let teamIdentifier: String
    /// Whether an ad hoc signature with ``signingIdentifier`` is also accepted.
    ///
    /// A stopgap until the app ships signed by ``teamIdentifier``: any program of the same user
    /// can sign itself ad hoc with the same identifier.
    public let acceptsAdHocSignature: Bool

    /// Creates the identity of a trusted launcher app.
    public init(signingIdentifier: String, teamIdentifier: String, acceptsAdHocSignature: Bool) {
        self.signingIdentifier = signingIdentifier
        self.teamIdentifier = teamIdentifier
        self.acceptsAdHocSignature = acceptsAdHocSignature
    }

    /// The code-signing requirements, in the requirement language of `codesign -R`, any one of
    /// which admits the app: the team-signed one first, then the ad hoc stopgap when accepted.
    ///
    /// Empty (nothing admitted) when an identifier holds a character outside letters, digits,
    /// `.` and `-`, so a value can never add a clause to a requirement.
    public var signingRequirements: [String] {
        guard Self.isPlainIdentifier(signingIdentifier),
              Self.isPlainIdentifier(teamIdentifier) else { return [] }
        let identifier = "identifier \"\(signingIdentifier)\""
        var requirements = [
            "anchor apple generic and \(identifier) and certificate leaf[subject.OU] = \"\(teamIdentifier)\"",
        ]
        if acceptsAdHocSignature {
            requirements.append(identifier)
        }
        return requirements
    }

    private static func isPlainIdentifier(_ value: String) -> Bool {
        !value.isEmpty && value.unicodeScalars.allSatisfy { scalar in
            scalar.isASCII
                && (scalar.properties.isAlphabetic || ("0"..."9").contains(scalar)
                    || scalar == "." || scalar == "-")
        }
    }
}
