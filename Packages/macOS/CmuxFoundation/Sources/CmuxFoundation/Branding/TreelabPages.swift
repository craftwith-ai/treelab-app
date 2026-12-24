public import Foundation

/// The web pages a brand sends people to. Upstream's pages are Manaflow's; a brand without
/// Manaflow's services (Treelab) opens none of them and names none in its texts.
extension AppBranding {
    /// The page at `address`, or `nil` when it is one of Manaflow's and this brand opens none:
    /// the link is then hidden.
    public func page(_ address: String) -> URL? {
        guard let url = URL(string: address) else { return nil }
        return !offersManaflowServices && Self.isManaflowPage(url) ? nil : url
    }

    /// The page at `address`, or this brand's guide in its place: for entries that promise
    /// documentation in general.
    public func docsPage(_ address: String) -> URL {
        page(address) ?? helpLinks.docs
    }

    /// `text` with this brand's guide in place of every address of Manaflow's.
    public func withOwnPages(_ text: String) -> String {
        guard !offersManaflowServices else { return text }
        let guide = helpLinks.docs.absoluteString
        return text.replacing(/https?:\/\/[^\s<>"'`()\[\]]*[^\s<>"'`()\[\].,;:!?]/.ignoresCase()) { match in
            page(String(match.output)) == nil ? guide : String(match.output)
        }
    }

    /// Whether `url` is on cmux.com or in Manaflow's GitHub organization.
    private static func isManaflowPage(_ url: URL) -> Bool {
        guard let host = url.host()?.lowercased() else { return false }
        switch host {
        case "github.com", "www.github.com", "raw.githubusercontent.com":
            return url.path().lowercased().split(separator: "/").first == "manaflow-ai"
        default:
            return host == "cmux.com" || host.hasSuffix(".cmux.com")
        }
    }

    /// Whether the app brokers `sudo` for its terminals. The broker runs only helpers signed by
    /// Manaflow's team, so elsewhere its approval window could never lead to anything.
    public var brokersSudo: Bool { offersManaflowServices }
}
