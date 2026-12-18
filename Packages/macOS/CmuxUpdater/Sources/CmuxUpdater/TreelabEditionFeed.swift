public import Foundation

public extension UpdateFeedResolver {
    /// cmux's own release feeds, the only ones Try cmux NEXT may turn into cmux NEXT's (files.cmux.com). A fork's own
    /// feed, such as Treelab's inert one, stays its own whatever choice the defaults hold: nothing reaches Manaflow.
    static func isCmuxReleaseFeed(_ feedURL: String) -> Bool {
        ["https://github.com/manaflow-ai/cmux/releases/", "https://files.cmux.com/"].contains { feedURL.hasPrefix($0) }
    }
}
