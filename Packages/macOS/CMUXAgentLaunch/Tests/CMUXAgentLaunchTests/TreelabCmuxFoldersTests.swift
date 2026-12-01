import Foundation
import Testing

@testable import CMUXAgentLaunch

/// External launchers come from the settings file the app reads (Treelab:
/// `~/.config/treelab/cmux.json`), never from the one of the user's cmux (lane dossier-cmuxterm, lot 04).
@Suite struct TreelabCmuxFoldersTests {
    @Test func launcherConfigReadsTheGivenSettingsFileOnly() throws {
        let fileManager = FileManager.default
        let root = fileManager.temporaryDirectory
            .appendingPathComponent("treelab-launcher-paths-\(UUID().uuidString)", isDirectory: true)
        defer { try? fileManager.removeItem(at: root) }
        let own = root.appendingPathComponent(".config/treelab/cmux.json")
        let cmux = root.appendingPathComponent(".config/cmux/cmux.json")
        for file in [own, cmux] {
            try fileManager.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data("{}".utf8).write(to: file)
        }

        let paths = AgentExternalLauncherRegistry.configPaths(userConfigFile: own.path, workingDirectory: nil)
        #expect(paths == [own.path])
        #expect(!paths.contains { $0.contains("/.config/cmux/") })
    }

    @Test func launcherLoadReadsTheGivenSettingsFile() throws {
        let fileManager = FileManager.default
        let root = fileManager.temporaryDirectory
            .appendingPathComponent("treelab-launchers-\(UUID().uuidString)", isDirectory: true)
        defer { try? fileManager.removeItem(at: root) }
        let own = root.appendingPathComponent(".config/treelab/cmux.json")
        let cmux = root.appendingPathComponent(".config/cmux/cmux.json")
        for (file, id) in [(own, "treelablauncher"), (cmux, "cmuxlauncher")] {
            try fileManager.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data("""
            { "agents": { "launchers": [
              { "id": "\(id)", "detect": { "argvExecutables": "\(id)" }, "resumeArgvPrefix": ["\(id)", "--"] }
            ] } }
            """.utf8).write(to: file)
        }

        let loaded = AgentExternalLauncherRegistry.load(
            userConfigFile: own.path,
            workingDirectory: nil,
            sanitize: { $0 }
        )
        #expect(loaded.launcher(id: "treelablauncher") != nil)
        #expect(loaded.launcher(id: "cmuxlauncher") == nil)
    }
}
