import CmuxFoundation
import Foundation
import Testing

@testable import CmuxControlSocket

/// Treelab caches phone task attachments in its own `~/.cache` folder, never in cmux's
/// (lane dossier-cmuxterm, lot 04).
@Suite struct TreelabCmuxFoldersTests {
    @Test func taskAttachmentCacheFollowsTheBrand() {
        let home = URL(fileURLWithPath: "/tmp/treelab-home", isDirectory: true)
        #expect(
            MobileTaskAttachmentStore.defaultRootURL(homeDirectory: home, branding: .treelab).path
                == "/tmp/treelab-home/.cache/treelab/task-attachments"
        )
        #expect(
            MobileTaskAttachmentStore.defaultRootURL(homeDirectory: home, branding: .cmux).path
                == "/tmp/treelab-home/.cache/cmux/task-attachments"
        )
    }
}
