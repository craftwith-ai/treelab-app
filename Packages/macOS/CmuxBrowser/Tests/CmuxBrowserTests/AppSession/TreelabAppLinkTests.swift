import CmuxBrowser
import CmuxFoundation
import Foundation
import Testing

/// A web link that asks cmux to hand its account over opens like any other link in Treelab.
@Suite("Treelab app links")
struct TreelabAppLinkTests {
    @Test func onlyCmuxHandsItsAccountOver() throws {
        let origin = try #require(URL(string: "https://cmux.com"))
        let link = try #require(URL(string: "https://cmux.com/dashboard?cmux_open_in_browser=split-right"))
        #expect(BrowserAppLinkOpenRequest(url: link, webOrigin: origin, branding: .treelab) == nil)
        #expect(BrowserAppLinkOpenRequest(url: link, webOrigin: origin, branding: .cmux) != nil)
    }
}
