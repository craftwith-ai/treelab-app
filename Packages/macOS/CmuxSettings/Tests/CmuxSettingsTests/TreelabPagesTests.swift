import CmuxFoundation
import Foundation
import Testing

/// Treelab opens no page of Manaflow's and names none in its texts; cmux keeps them all.
@Suite("Treelab pages")
struct TreelabPagesTests {
    private static let manaflow = [
        "https://cmux.com/docs/concepts",
        "https://www.cmux.com/pricing",
        "https://CMUX.com/docs",
        "https://github.com/manaflow-ai/cmux/blob/main/docs/local-tmux.md",
        "https://raw.githubusercontent.com/manaflow-ai/cmux/main/docs/feed.md",
    ]
    private static let others = [
        "https://treelab.sh/fr/guide/",
        "https://github.com/craftwith-ai/treelab-app",
        "https://agent-browser.dev/commands",
        "https://notcmux.com/docs",
        "https://github.com/manaflow-ai-fork/cmux",
    ]

    @Test(arguments: manaflow) func treelabOpensNoManaflowPage(_ address: String) {
        #expect(AppBranding.treelab.page(address) == nil)
        #expect(AppBranding.treelab.docsPage(address) == AppBranding.treelab.helpLinks.docs)
        #expect(AppBranding.cmux.page(address)?.absoluteString == address)
    }

    @Test(arguments: others) func otherPagesStay(_ address: String) {
        #expect(AppBranding.treelab.page(address)?.absoluteString == address)
        #expect(AppBranding.treelab.docsPage(address).absoluteString == address)
    }

    @Test func textsNameTreelabsGuide() {
        let text = "read https://cmux.com/docs/dock. [a](https://github.com/manaflow-ai/cmux/blob/main/a.md#b) · [c](https://agent-browser.dev/)"
        let guide = AppBranding.treelab.helpLinks.docs.absoluteString
        #expect(AppBranding.treelab.withOwnPages(text) == "read \(guide). [a](\(guide)) · [c](https://agent-browser.dev/)")
        #expect(AppBranding.cmux.withOwnPages(text) == text)
    }

    @Test func onlyCmuxBrokersSudo() {
        #expect(!AppBranding.treelab.brokersSudo)
        #expect(AppBranding.cmux.brokersSudo)
    }
}
