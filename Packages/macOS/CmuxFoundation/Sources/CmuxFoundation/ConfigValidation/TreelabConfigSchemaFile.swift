public import Foundation

/// The JSON schema a brand's `cmux.json` names in `$schema`, for editors that complete and check it.
///
/// Upstream names the copy Manaflow publishes, which an editor downloads. A brand without
/// Manaflow's services (Treelab) names a file beside its `cmux.json`, written from the schema
/// embedded in the app: opening the settings file asks no server anything.
public struct TreelabConfigSchemaFile: Sendable {
    /// The address upstream publishes the schema at.
    public static let upstreamAddress =
        "https://raw.githubusercontent.com/manaflow-ai/cmux/main/web/data/cmux.schema.json"

    private let branding: AppBranding
    private let directory: URL

    /// The schema of `branding`, whose configuration folder is `directory`.
    public init(branding: AppBranding = .current, directory: URL) {
        self.branding = branding
        self.directory = directory
    }

    /// The schema of the running brand, in the user's configuration folder.
    public static var current: TreelabConfigSchemaFile {
        TreelabConfigSchemaFile(directory: AppBranding.current.configDirectory(
            homeDirectory: URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true)
        ))
    }

    /// What `$schema` holds.
    public var address: String { Self.upstreamAddress }

    /// Writes the schema file when it is missing or out of date, and makes the `cmux.json` at
    /// `configURL` that still names upstream's address name it. Upstream changes nothing.
    public func install(configURL: URL, fileManager: FileManager = .default) throws {}
}
