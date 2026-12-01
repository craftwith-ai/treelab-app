import CmuxFoundation
import Foundation
import Testing

@testable import CmuxWorkspaces

/// Treelab's session snapshot, its backup and the `session-history/` archive live in Treelab's
/// own Application Support folder, never in the `cmux/` folder of the user's cmux
/// (lane dossier-cmuxterm, lot 03).
@Suite struct TreelabApplicationSupportTests {
    private let support = URL(fileURLWithPath: "/tmp/treelab-app-support", isDirectory: true)

    @Test func treelabSessionFilesLiveInItsOwnFolder() {
        let location = SessionSnapshotFileLocation(appSupportDirectory: support, branding: .treelab)
        #expect(location.cmuxDirectoryURL.path == "/tmp/treelab-app-support/sh.treelab.app")
        #expect(
            location.primaryFileURL(bundleIdentifier: "sh.treelab.app").path
                == "/tmp/treelab-app-support/sh.treelab.app/session-sh.treelab.app.json"
        )
        #expect(
            location.backupFileURL(bundleIdentifier: "sh.treelab.app").path
                == "/tmp/treelab-app-support/sh.treelab.app/session-sh.treelab.app-previous.json"
        )
    }

    @Test func cmuxKeepsItsUpstreamFolder() {
        let location = SessionSnapshotFileLocation(appSupportDirectory: support, branding: .cmux)
        #expect(
            location.primaryFileURL(bundleIdentifier: "com.cmuxterm.app").path
                == "/tmp/treelab-app-support/cmux/session-com.cmuxterm.app.json"
        )
        // The package test host is not Treelab: the default brand keeps upstream's folder.
        #expect(SessionSnapshotFileLocation(appSupportDirectory: support).cmuxDirectoryURL.lastPathComponent == "cmux")
    }
}
