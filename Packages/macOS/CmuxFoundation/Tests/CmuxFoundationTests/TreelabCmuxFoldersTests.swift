import Foundation
import Testing

@testable import CmuxFoundation

/// Treelab keeps its logs, caches and state in its own folders, never in those of the user's
/// cmux; cmux keeps exactly its paths (lane dossier-cmuxterm, lot 04).
@Suite struct TreelabCmuxFoldersTests {
    private let library = URL(fileURLWithPath: "/tmp/treelab-library", isDirectory: true)
    private let home = URL(fileURLWithPath: "/tmp/treelab-home", isDirectory: true)

    @Test func logsFolderFollowsTheBrand() {
        let logs = library.appendingPathComponent("Logs", isDirectory: true)
        #expect(AppBranding.treelab.logsDirectory(in: logs).path == "/tmp/treelab-library/Logs/sh.treelab.app")
        #expect(AppBranding.cmux.logsDirectory(in: logs).path == "/tmp/treelab-library/Logs/cmux")
    }

    @Test func flatLogFileFollowsTheBrand() {
        let logs = library.appendingPathComponent("Logs", isDirectory: true)
        #expect(
            AppBranding.treelab.logFile(named: "update", in: logs).path
                == "/tmp/treelab-library/Logs/sh.treelab.app-update.log"
        )
        #expect(AppBranding.cmux.logFile(named: "update", in: logs).path == "/tmp/treelab-library/Logs/cmux-update.log")
        #expect(AppBranding.cmux.logFile(named: "focus", in: logs).path == "/tmp/treelab-library/Logs/cmux-focus.log")
    }

    @Test func cachesFolderFollowsTheBrand() {
        let caches = library.appendingPathComponent("Caches", isDirectory: true)
        #expect(AppBranding.treelab.cachesDirectory(in: caches).path == "/tmp/treelab-library/Caches/sh.treelab.app")
        #expect(AppBranding.cmux.cachesDirectory(in: caches).path == "/tmp/treelab-library/Caches/cmux")
    }

    @Test func dotCacheFolderFollowsTheBrand() {
        #expect(AppBranding.treelab.dotCacheDirectory(homeDirectory: home).path == "/tmp/treelab-home/.cache/treelab")
        #expect(AppBranding.cmux.dotCacheDirectory(homeDirectory: home).path == "/tmp/treelab-home/.cache/cmux")
    }

    @Test func stateFolderUnderXDGStateHomeFollowsTheBrand() {
        let xdg = URL(fileURLWithPath: "/tmp/treelab-xdg-state", isDirectory: true)
        #expect(AppBranding.treelab.stateDirectory(xdgStateHome: xdg).path == "/tmp/treelab-xdg-state/treelab")
        #expect(AppBranding.cmux.stateDirectory(xdgStateHome: xdg).path == "/tmp/treelab-xdg-state/cmux")
    }

    @Test func configFolderDisplayPathFollowsTheBrand() {
        #expect(AppBranding.treelab.configDirectoryDisplayPath == "~/.config/treelab")
        #expect(AppBranding.cmux.configDirectoryDisplayPath == "~/.config/cmux")
    }

    @Test func siblingIdentifierFollowsTheBrand() {
        #expect(AppBranding.treelab.siblingIdentifier(named: "simulator-tools") == "sh.treelab.simulator-tools")
        #expect(AppBranding.cmux.siblingIdentifier(named: "simulator-tools") == "com.cmuxterm.simulator-tools")
    }
}
