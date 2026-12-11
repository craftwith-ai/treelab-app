import Foundation
import Testing

@testable import TreelabLanes

/// Lot 01 of lane panneau-sobre (agreement of 2026-12-04, "lecteur sobre"): off screen the panel publishes nothing and
/// groups lab's calls; the rare signals (a process end, a wake date) still call at once; a `DEFER=` path waits as long
/// as lab allows; on screen a burst gives one call; back on screen one read is published at once.
@Suite("Sober reader: paused off screen, bursts grouped, DEFER honoured")
struct SoberReaderTests {
    /// Short windows on screen, long ones off screen: what runs off screen within a test's few hundred milliseconds
    /// ran at once, not at the end of a window.
    static let pace = LanesPace(shownRead: .milliseconds(50), shownRefresh: .milliseconds(200),
                                hiddenRead: .seconds(20), hiddenRefresh: .seconds(20))
    static let api = LabCommand.snapshot(readerPID: 777, project: LabName("demo"), lane: LabName("api"))
    /// Lane `api` watches a live session's status that lab lets wait one second, as it writes `DEFER=` for real.
    static func deferring(_ tmp: TemporaryFolder) -> String {
        let session = tmp.url.appendingPathComponent("sessions/9.json").path
        return "WATCH=\(session)\nDEFER=\(session)\nDEFER_WITHIN=1"
    }

    struct Rig {
        let tmp: TemporaryFolder
        let snap: URL
        let runner = RecordingLabRunner()
        let files = ScriptedWatcher()
        let entries = ScriptedWatcher()
        let exits = ScriptedExits()
        let service: LanesService
        var lot: String { tmp.url.appendingPathComponent("docs/lots/api/lot-01.md").path }
        var session: String { tmp.url.appendingPathComponent("sessions/9.json").path }

        /// - Parameter extra: more lines for lane `api`, written from the rig's own folder.
        init(api extra: (TemporaryFolder) -> String = { _ in "" }) throws {
            tmp = try TemporaryFolder()
            snap = try LanesServiceTests().fixture(tmp, api: extra(tmp))
            service = LanesService(reader: SnapshotFolderReader(folder: snap), runner: runner, readerPID: 777,
                                   files: files, entries: entries, exits: exits, pace: SoberReaderTests.pace)
        }
    }

    /// How many times lab was asked for lane `api`.
    static func calls(_ runner: RecordingLabRunner) async -> Int {
        await runner.commands.filter { $0 == api }.count
    }

    /// Keeps every state the service publishes, in order.
    actor StateRecorder {
        private(set) var states: [LanesState] = []
        private var task: Task<Void, Never>?

        func follow(_ service: LanesService) async {
            let stream = await service.states()
            task = Task { for await state in stream { self.keep(state) } }
        }

        private func keep(_ state: LanesState) { states.append(state) }
        var count: Int { states.count }
        var last: LanesState? { states.last }
        func stop() { task?.cancel() }
    }

    @Test("on screen, five changes of one document in a burst give one targeted snapshot")
    func burstOnScreen() async throws {
        let rig = try Rig()
        let runner = rig.runner
        await rig.service.start()
        for _ in 1...5 {
            rig.files.emit(rig.lot)
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(await eventually { await Self.calls(runner) >= 1 })
        try await Task.sleep(for: .milliseconds(500))
        let burst = await Self.calls(runner)
        #expect(burst == 1, "a burst of 5 gave \(burst) calls")
        await rig.service.stop()
    }

    @Test("off screen nothing is published and a document waits; back on screen one read is published and the lane is refreshed once")
    func pauseThenResume() async throws {
        let rig = try Rig()
        let runner = rig.runner
        await rig.service.start()
        let recorder = StateRecorder()
        await recorder.follow(rig.service)
        #expect(await eventually { await recorder.last?.loaded == true })
        await rig.service.setDisplayed(false)
        let shownBefore = await recorder.count
        try rig.tmp.replaceLikeLab("snap/projects/demo/lanes/web", "PROJECT=demo\nLANE=web\nSESSION=live\n")
        rig.entries.emit(rig.snap.appendingPathComponent("projects/demo/lanes").path)
        rig.files.emit(rig.lot)
        try await Task.sleep(for: .milliseconds(500))
        let published = await recorder.count
        #expect(published == shownBefore, "published off screen")
        let seen = await Self.calls(runner)
        #expect(seen == 0, "lab ran off screen for a document")

        await rig.service.setDisplayed(true)
        #expect(await eventually { await recorder.last?.snapshot.total.working == 1 })
        #expect(await eventually { await Self.calls(runner) == 1 })
        try await Task.sleep(for: .milliseconds(400))
        #expect(await Self.calls(runner) == 1)
        await recorder.stop()
        await rig.service.stop()
    }

    @Test("back on screen while an off-screen burst still runs: each lane is asked once")
    func resumeDuringBurst() async throws {
        let project = LabCommand.snapshot(readerPID: 777, project: LabName("demo"), lane: nil)
        let tmp = try TemporaryFolder()
        let snap = try LanesServiceTests().fixture(tmp)
        let runner = GatedLabRunner(holding: project)
        let files = ScriptedWatcher()
        let entries = ScriptedWatcher()
        let pace = LanesPace(shownRead: .milliseconds(50), shownRefresh: .milliseconds(200),
                             hiddenRead: .seconds(20), hiddenRefresh: .milliseconds(100))
        let service = LanesService(reader: SnapshotFolderReader(folder: snap), runner: runner, readerPID: 777,
                                   files: files, entries: entries, exits: ScriptedExits(), pace: pace)
        await service.start()
        await service.setDisplayed(false)
        // The project sorts first: its call is held while the lane still waits in the burst.
        entries.emit(tmp.url.appendingPathComponent("work/demo/.worktrees").path)
        files.emit(tmp.url.appendingPathComponent("docs/lots/api/lot-01.md").path)
        #expect(await eventually { await runner.commands.contains(project) })
        await service.setDisplayed(true)
        #expect(await eventually { await runner.commands.contains(Self.api) })
        await runner.open()
        try await Task.sleep(for: .milliseconds(300))
        #expect(await runner.commands.filter { $0 == project }.count == 1)
        #expect(await runner.commands.filter { $0 == Self.api }.count == 1)
        await service.stop()
    }

    @Test("off screen, a watched process's end and a wake date still call for their snapshot at once")
    func rareSignalsOffScreen() async throws {
        let at = Int(Date().timeIntervalSince1970) + 2
        let rig = try Rig { _ in "WAKE_AT=\(at)" }
        let runner = rig.runner
        await rig.service.start()
        await rig.service.setDisplayed(false)
        rig.exits.end(4242)
        #expect(await eventually(1) { await Self.calls(runner) == 1 })
        #expect(await eventually(5) { await Self.calls(runner) == 2 })
        await rig.service.stop()
    }

    @Test("a change of a DEFER= path waits up to DEFER_WITHIN=, then calls for one snapshot")
    func deferredChange() async throws {
        let rig = try Rig(api: Self.deferring)
        let runner = rig.runner
        await rig.service.start()
        rig.files.emit(rig.session)
        try await Task.sleep(for: .milliseconds(600))
        let seen = await Self.calls(runner)
        #expect(seen == 0, "a DEFER= change ran before DEFER_WITHIN=")
        #expect(await eventually(3) { await Self.calls(runner) == 1 })
        try await Task.sleep(for: .milliseconds(300))
        #expect(await Self.calls(runner) == 1)
        await rig.service.stop()
    }

    @Test("a deferred change is carried by an earlier snapshot of its lane: no second call at its deadline")
    func deferredCarried() async throws {
        let rig = try Rig(api: Self.deferring)
        let runner = rig.runner
        await rig.service.start()
        rig.files.emit(rig.session)
        rig.files.emit(rig.lot)
        #expect(await eventually { await Self.calls(runner) == 1 })
        try await Task.sleep(for: .milliseconds(1_500))
        let seen = await Self.calls(runner)
        #expect(seen == 1, "the deferred change ran again after the lane's snapshot")
        await rig.service.stop()
    }

    @Test("DEFER= and DEFER_WITHIN= are read; a missing, invalid or non-positive delay defers nothing")
    func deferRead() throws {
        func lane(_ extra: String) throws -> LaneRecord {
            let block = try #require(KeyValueBlockParser().blocks(in: "PROJECT=p\nLANE=l\nWATCH=/s.json\nWATCH=/lot.md\n\(extra)").first)
            return try #require(LaneRecord(block: block))
        }
        let ok = try lane("DEFER=/s.json\nDEFER_WITHIN=600")
        #expect(ok.deferPaths == ["/s.json"])
        #expect(ok.deferWithin == 600)
        let target = LaneTarget(project: "p", lane: "l")
        let plan = LaneWatchPlan(projects: [], lanes: [ok], now: Date())
        #expect(plan.waits(for: "/s.json").later == [target: 600])
        #expect(plan.waits(for: "/s.json").now.isEmpty)
        #expect(plan.waits(for: "/lot.md").now == [target])
        #expect(plan.waits(for: "/lot.md").later.isEmpty)
        // A day at most: a larger delay is cut, never trusted as is.
        #expect(try lane("DEFER=/s.json\nDEFER_WITHIN=999999").deferWithin == LaneRecord.longestDefer)
        for bad in ["", "DEFER_WITHIN=abc", "DEFER_WITHIN=0", "DEFER_WITHIN=-5", "DEFER_WITHIN=nan"] {
            let record = try lane("DEFER=/s.json\n\(bad)")
            let plan = LaneWatchPlan(projects: [], lanes: [record], now: Date())
            #expect(plan.waits(for: "/s.json").now == [target], "\(bad)")
            #expect(plan.waits(for: "/s.json").later.isEmpty, "\(bad)")
        }
        // A DEFER= path lab does not watch defers nothing.
        let unwatched = try lane("DEFER=/other.json\nDEFER_WITHIN=600")
        #expect(LaneWatchPlan(projects: [], lanes: [unwatched], now: Date()).waits(for: "/other.json").later.isEmpty)
    }

    @Test("a lab that closes its outputs before it ends: its exit code is still waited for")
    func runnerWaitsForTheEnd() async throws {
        let tmp = try TemporaryFolder()
        let lab = try tmp.write("lab", "#!/bin/sh\necho early\nexec >&- 2>&-\nsleep 0.3\nexit 3\n", mode: 0o755)
        let output = try await ProcessLabCommandRunner(executable: lab).run(.snapshot(readerPID: 1, project: nil, lane: nil))
        #expect(output.status == 3)
        #expect(output.standardOutput == "early\n")
    }
}

@Suite("When the lanes panel counts as displayed")
struct LanesDisplayRuleTests {
    typealias Window = LanesDisplayRule.Window
    static let shown = Window(showsLanes: true, onScreen: true, miniaturized: false, occlusionVisible: true)

    func displayed(_ windows: [Window], appHidden: Bool = false, screensAsleep: Bool = false, sessionActive: Bool = true) -> Bool {
        LanesDisplayRule.isDisplayed(appHidden: appHidden, screensAsleep: screensAsleep, sessionActive: sessionActive, windows: windows)
    }

    @Test("a main window on screen and not covered shows the panel")
    func shownWindow() {
        #expect(displayed([Self.shown]))
    }

    @Test("hidden app, no window, closed, minimized, covered or a window without lanes: paused")
    func paused() {
        #expect(!displayed([]))
        #expect(!displayed([Self.shown], appHidden: true))
        var off = Self.shown; off.onScreen = false
        var mini = Self.shown; mini.miniaturized = true
        var covered = Self.shown; covered.occlusionVisible = false
        var settings = Self.shown; settings.showsLanes = false
        #expect(!displayed([off]))
        #expect(!displayed([mini]))
        #expect(!displayed([covered]))
        #expect(!displayed([settings]))
        #expect(displayed([off, mini, covered, Self.shown]))
    }

    @Test("screens asleep or the macOS session switched away: paused")
    func sessionAndScreens() {
        #expect(!displayed([Self.shown], screensAsleep: true))
        #expect(!displayed([Self.shown], sessionActive: false))
    }
}
