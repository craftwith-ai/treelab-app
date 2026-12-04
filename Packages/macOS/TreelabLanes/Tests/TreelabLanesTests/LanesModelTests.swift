import Foundation
import Testing

@testable import TreelabLanes

@Suite("The window reads lab's lanes")
@MainActor
struct LanesModelTests {
    /// Two waiting lanes (api older than web), one stopped (old), one working, one permanent at rest.
    func fixture(_ tmp: TemporaryFolder) throws -> URL {
        let snap = try tmp.folder("snap")
        let root = tmp.url.appendingPathComponent("work/demo").path
        try tmp.write("snap/version", "1.8.2\n")
        try tmp.write("snap/projects/demo/project", "PROJECT=demo\nROOT=\(root)\n")
        let t = Date(timeIntervalSince1970: 1_700_000_000)
        try tmp.write("work/demo/.worktrees/api/.lab/waits-for", "q\n", mode: 0o600, date: t)
        try tmp.write("work/demo/.worktrees/web/.lab/waits-for", "q\n", mode: 0o600, date: t.addingTimeInterval(60))
        try tmp.write("work/demo/.worktrees/tower2/.lab/meta", "permanent=yes\n", mode: 0o600)
        let lanes: [(String, String)] = [
            ("api", "WAITS_FOR=you\nWHY=question waiting: x\nSESSION=live\nFOR_YOU=yes\nBATCH=lot-02-api\nWRITTEN=\(root)/.worktrees/api/.lab/waits-for\n"),
            ("web", "WAITS_FOR=you\nWHY=permission requested: Bash\nSESSION=live\nFOR_YOU=yes\nWRITTEN=\(root)/.worktrees/web/.lab/waits-for\n"),
            ("old", "WAITS_FOR=nothing\nSESSION=none\nFOR_YOU=no\n"),
            ("run", "WAITS_FOR=nothing\nSESSION=live\nFOR_YOU=no\n"),
            ("tower2", "WAITS_FOR=nothing\nSESSION=none\nFOR_YOU=no\nWATCH=\(root)/.worktrees/tower2/.lab/meta\n"),
        ]
        for (lane, extra) in lanes { try tmp.write("snap/projects/demo/lanes/\(lane)", "PROJECT=demo\nLANE=\(lane)\n" + extra) }
        return snap
    }

    func model(_ snap: URL, _ runner: RecordingLabRunner) async -> LanesModel {
        let service = LanesService(reader: SnapshotFolderReader(folder: snap), runner: runner, readerPID: 9,
                                   files: ScriptedWatcher(), entries: ScriptedWatcher(), exits: ScriptedExits())
        let model = LanesModel(service: service)
        model.start()
        _ = await eventually { await MainActor.run { model.state.loaded } }
        return model
    }

    @Test("the model follows lab's lanes: each project's indicators, nothing sent to lab but the reader declaration")
    func reads() async throws {
        let tmp = try TemporaryFolder()
        let runner = RecordingLabRunner()
        let model = await model(try fixture(tmp), runner)
        #expect(model.state.snapshot.total == StatusCounts(waitingForYou: 2, working: 1, stopped: 1, offCounter: 1))
        #expect(model.state.snapshot.projects.map(\.counts.counted) == [4])
        #expect(await runner.commands.allSatisfy { if case .snapshot = $0 { true } else { false } })
    }

    @Test("folders are matched to projects and lanes by path, never by name")
    func locate() async throws {
        let tmp = try TemporaryFolder()
        let model = await model(try fixture(tmp), RecordingLabRunner())
        let root = tmp.url.appendingPathComponent("work/demo").path
        #expect(model.location(forDirectory: root)?.project.id == "demo")
        #expect(model.location(forDirectory: root)?.lane == nil)
        #expect(model.location(forDirectory: root + "/.worktrees/api/Sources/")?.lane?.id == "demo/api")
        #expect(model.location(forDirectory: root + "/.worktrees/ghost")?.lane == nil)
        #expect(model.location(forDirectory: root + "-copy") == nil)
        #expect(model.location(forDirectory: "/elsewhere/demo") == nil)
    }

    @Test("the on-screen state reaches the service in order: off screen nothing is shown, back on screen the lanes are read again")
    func displayed() async throws {
        let tmp = try TemporaryFolder()
        let service = LanesService(reader: SnapshotFolderReader(folder: try fixture(tmp)), runner: RecordingLabRunner(), readerPID: 9,
                                   files: ScriptedWatcher(), entries: ScriptedWatcher(), exits: ScriptedExits())
        let model = LanesModel(service: service)
        model.start()
        #expect(await eventually { await MainActor.run { model.state.loaded } })
        model.setDisplayed(false)
        model.setDisplayed(true)
        model.setDisplayed(false)
        #expect(await eventually { await service.displayed == false })
        try tmp.replaceLikeLab("snap/projects/demo/lanes/old", "PROJECT=demo\nLANE=old\nWAITS_FOR=nothing\nSESSION=live\nFOR_YOU=no\n")
        await service.reload()
        try await Task.sleep(for: .milliseconds(200))
        #expect(model.state.snapshot.total.working == 1, "a read was shown off screen")
        model.setDisplayed(true)
        #expect(await eventually { await MainActor.run { model.state.snapshot.total.working == 2 } })
    }
}
