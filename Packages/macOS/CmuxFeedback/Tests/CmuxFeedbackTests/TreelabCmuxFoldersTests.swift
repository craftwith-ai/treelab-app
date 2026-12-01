import CmuxFoundation
import Foundation
import Testing

@testable import CmuxFeedback

/// Treelab writes feedback bundles in its own `~/.cache` folder, never in cmux's
/// (lane dossier-cmuxterm, lot 04).
@Suite struct TreelabCmuxFoldersTests {
    @Test func dogfoodFeedbackCacheFollowsTheBrand() {
        let home = URL(fileURLWithPath: "/tmp/treelab-home", isDirectory: true)
        #expect(
            DogfoodFeedbackService.defaultCacheRoot(homeDirectory: home, branding: .treelab).path
                == "/tmp/treelab-home/.cache/treelab-dogfood-feedback"
        )
        #expect(
            DogfoodFeedbackService.defaultCacheRoot(homeDirectory: home, branding: .cmux).path
                == "/tmp/treelab-home/.cache/cmux-dogfood-feedback"
        )
    }
}
