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

    /// The address upstream gave the schema before `cmux.json` existed.
    private static let formerUpstreamAddress =
        "https://raw.githubusercontent.com/manaflow-ai/cmux/main/web/data/cmux-settings.schema.json"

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
    public var address: String {
        branding.offersManaflowServices ? Self.upstreamAddress : fileURL.absoluteString
    }

    private var fileURL: URL { directory.appendingPathComponent("cmux.schema.json", isDirectory: false) }

    /// Writes the schema file when it is missing or out of date, and makes the `cmux.json` at
    /// `configURL` that still names upstream's address name it. Upstream changes nothing.
    public func install(configURL: URL, fileManager: FileManager = .default) throws {
        guard !branding.offersManaflowServices else { return }
        let schema = Data(String(decoding: CmuxEmbeddedConfigSchema.data, as: UTF8.self)
            .replacingOccurrences(of: Self.upstreamAddress, with: address).utf8)
        if fileManager.contents(atPath: fileURL.path) != schema {
            try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
            try schema.write(to: fileURL, options: .atomic)
        }

        // An atomic write replaces the file: follow a link to its target, keep the target's mode.
        let target = configURL.resolvingSymlinksInPath()
        guard let data = fileManager.contents(atPath: target.path),
              let source = String(data: data, encoding: .utf8) else { return }
        let moved = [Self.upstreamAddress, Self.formerUpstreamAddress]
        let updated = source.replacing(/("\$schema"\s*:\s*")([^"]*)"/) { match in
            // JSONSerialization writes `/` as `\/`.
            moved.contains(match.output.2.replacingOccurrences(of: "\\/", with: "/"))
                ? "\(match.output.1)\(address)\"" : String(match.output.0)
        }
        guard updated != source else { return }
        let mode = try fileManager.attributesOfItem(atPath: target.path)[.posixPermissions]
        try Data(updated.utf8).write(to: target, options: .atomic)
        if let mode { try fileManager.setAttributes([.posixPermissions: mode], ofItemAtPath: target.path) }
    }
}
