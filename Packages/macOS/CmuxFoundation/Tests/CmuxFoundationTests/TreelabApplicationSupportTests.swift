import Foundation
import Testing

@testable import CmuxFoundation

/// Treelab keeps its Application Support files in its own folder and never loads nor watches
/// the Ghostty config of the user's cmux Release build (lane dossier-cmuxterm, lot 03).
@Suite struct TreelabApplicationSupportTests {
    @Test func applicationSupportFolderFollowsTheBrand() {
        let support = URL(fileURLWithPath: "/tmp/treelab-app-support", isDirectory: true)
        #expect(AppBranding.treelab.applicationSupportDirectory(in: support).path == "/tmp/treelab-app-support/sh.treelab.app")
        #expect(AppBranding.cmux.applicationSupportDirectory(in: support).path == "/tmp/treelab-app-support/cmux")
    }

    @Test func releaseConfigIdentifierFollowsTheBrand() {
        #expect(CmuxGhosttyConfigPathResolver.releaseBundleIdentifier(for: .treelab) == "sh.treelab.app")
        #expect(CmuxGhosttyConfigPathResolver.releaseBundleIdentifier(for: .cmux) == "com.cmuxterm.app")
    }

    @Test func packageTestHostKeepsUpstreamReleaseIdentifier() {
        // The package test host is not Treelab: upstream values stay.
        #expect(CmuxGhosttyConfigPathResolver.releaseBundleIdentifier == "com.cmuxterm.app")
        #expect(CmuxGhosttyConfigPathResolver().releaseIdentifier == "com.cmuxterm.app")
    }

    @Test func treelabNeverLoadsTheCmuxReleaseConfig() throws {
        let fileManager = FileManager.default
        let support = fileManager.temporaryDirectory
            .appendingPathComponent("treelab-app-support-\(UUID().uuidString)", isDirectory: true)
        defer { try? fileManager.removeItem(at: support) }
        let cmuxConfig = support
            .appendingPathComponent("com.cmuxterm.app", isDirectory: true)
            .appendingPathComponent("config.ghostty", isDirectory: false)
        try fileManager.createDirectory(at: cmuxConfig.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("theme = cmux-release\n".utf8).write(to: cmuxConfig)

        let treelab = CmuxGhosttyConfigPathResolver(branding: .treelab)
        #expect(treelab.loadConfigURLs(currentBundleIdentifier: nil, appSupportDirectory: support).isEmpty)
        #expect(treelab.loadConfigURLs(currentBundleIdentifier: "sh.treelab.app", appSupportDirectory: support).isEmpty)
        #expect(
            treelab.configDirectoryURL(currentBundleIdentifier: nil, appSupportDirectory: support).lastPathComponent
                == "sh.treelab.app"
        )

        let cmux = CmuxGhosttyConfigPathResolver(branding: .cmux)
        let cmuxURLs = cmux.loadConfigURLs(currentBundleIdentifier: "com.cmuxterm.app.debug", appSupportDirectory: support)
        #expect(cmuxURLs.map { $0.deletingLastPathComponent().lastPathComponent } == ["com.cmuxterm.app"])
    }

    @Test func treelabChannelBuildFallsBackToTheTreelabReleaseConfig() throws {
        let fileManager = FileManager.default
        let support = fileManager.temporaryDirectory
            .appendingPathComponent("treelab-app-support-\(UUID().uuidString)", isDirectory: true)
        defer { try? fileManager.removeItem(at: support) }
        for folder in ["sh.treelab.app", "com.cmuxterm.app"] {
            let config = support
                .appendingPathComponent(folder, isDirectory: true)
                .appendingPathComponent("config.ghostty", isDirectory: false)
            try fileManager.createDirectory(at: config.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data("theme = \(folder)\n".utf8).write(to: config)
        }

        // A Treelab channel build without its own config falls back to Treelab's Release folder.
        let treelab = CmuxGhosttyConfigPathResolver(branding: .treelab)
        let urls = treelab.loadConfigURLs(currentBundleIdentifier: "sh.treelab.app.debug", appSupportDirectory: support)
        #expect(urls.map { $0.deletingLastPathComponent().lastPathComponent } == ["sh.treelab.app"])
    }
}
