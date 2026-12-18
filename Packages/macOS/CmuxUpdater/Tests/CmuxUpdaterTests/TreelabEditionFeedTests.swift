import Foundation
import Testing
@testable import CmuxUpdater

/// Treelab reads its own update feed and never cmux NEXT's: Try cmux NEXT turns only cmux's own release feeds into
/// NEXT's (files.cmux.com), so a `next` choice left in the defaults cannot send a Treelab update check to Manaflow.
@MainActor
@Suite struct TreelabEditionFeedTests {
    private func driver(_ choice: String?, feed: String) throws -> UpdateDriver {
        let suite = "TreelabEditionFeedTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defaults.removePersistentDomain(forName: suite)
        EditionPreference(defaults: defaults).set(choice)
        return UpdateDriver(model: UpdateStateModel(), log: NoopUpdateLog(), clock: SystemUpdateClock(),
                            editionDefaults: defaults, infoFeedURLProvider: { feed })
    }

    /// The inert feed `scripts/treelab/build.sh` writes in Treelab's Info.plist, and any other feed of a fork.
    private static let ownFeeds = [
        "https://127.0.0.1:9/treelab-appcast.xml",
        "https://updates.example.org/stable/appcast.xml",
    ]

    @Test func aNextChoiceLeavesAnOwnFeedAlone() throws {
        for feed in Self.ownFeeds {
            let resolved = UpdateFeedResolver().resolve(infoFeedURL: feed)
            let driver = try driver(EditionPreference.nextValue, feed: feed)
            #expect(driver.editionFeedURL(resolved) == resolved.url, "\(feed) turned into cmux NEXT's feed")
            #expect(!UpdateFeedResolver().canTryNext(infoFeedURL: feed), "\(feed) offers Try cmux NEXT")
        }
    }

    /// cmux keeps its behaviour: its own stable feed still reads NEXT's after Try cmux NEXT.
    @Test func cmuxOwnStableFeedStillTriesNext() throws {
        let feed = "https://github.com/manaflow-ai/cmux/releases/latest/download/appcast.xml"
        let resolved = UpdateFeedResolver().resolve(infoFeedURL: feed)
        let expected = resolved.channel.nextEditionFeedURL() ?? resolved.url
        #expect(try driver(EditionPreference.nextValue, feed: feed).editionFeedURL(resolved) == expected)
    }
}
