public import CmuxFoundation

/// Socket methods a brand refuses because they lead to a Manaflow service it does not offer
/// (Treelab): account and teams, billing, CodeRouter, feedback. `auth.login` stays: it is the
/// control socket's own password check, on this Mac.
public struct TreelabServiceMethodPolicy: Sendable {
    /// The error code of a refused method.
    public static let refusalCode = "service_unavailable"

    private static let servicePrefixes = ["auth.", "billing.", "vm.billing_", "coderouter.", "feedback."]

    private let branding: AppBranding

    /// Creates the policy for `branding` (the running app's brand by default).
    public init(branding: AppBranding = .current) {
        self.branding = branding
    }

    /// Whether this brand answers `method`.
    public func allows(method: String) -> Bool {
        branding.offersManaflowServices
            || method == "auth.login"
            || !Self.servicePrefixes.contains { method.hasPrefix($0) }
    }

    /// What a refused caller reads.
    public var refusalMessage: String {
        "\(branding.displayName) has no online account, billing, CodeRouter or feedback service."
    }
}
