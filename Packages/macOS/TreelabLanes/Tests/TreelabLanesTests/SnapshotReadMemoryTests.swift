import Foundation
import os
import Testing

@testable import TreelabLanes

/// lab rewrites one file of `~/.lab/state/app-snapshot` at a time, and each rewrite read the whole
/// folder again: every project, lane and `.lab/meta` file reopened and parsed (lot-03 repos-processeur).
/// A file whose `lstat` fingerprint has not moved is now taken from the last accepted read; a new or
/// changed one still goes through ``SnapshotFileGate``.
@Suite("Reading only the snapshot files that changed")
struct SnapshotReadMemoryTests {
    /// Counts the files the gate opens.
    final class OpenCounter: Sendable {
        private let opened = OSAllocatedUnfairLock<[String]>(initialState: [])
        var paths: [String] { opened.withLock { $0 } }
        func record(_ path: String) { opened.withLock { $0.append(path) } }
        func reset() { opened.withLock { $0.removeAll() } }
    }

    func reader(_ snap: URL, _ counter: OpenCounter) -> SnapshotFolderReader {
        SnapshotFolderReader(folder: snap, gate: SnapshotFileGate(openObserver: { counter.record($0) }))
    }

    @Test("a second read of an unchanged folder opens no file and gives the same result")
    func unchangedFilesAreNotOpenedAgain() throws {
        let tmp = try TemporaryFolder()
        let snap = try SnapshotFolderReaderTests().fixture(tmp)
        let counter = OpenCounter()
        let reader = reader(snap, counter)
        let first = try reader.read()
        // version, project, 3 lanes, 1 meta, 2 waits-for dates.
        #expect(counter.paths.count == 8)
        counter.reset()
        let second = try reader.read()
        #expect(counter.paths.isEmpty)
        #expect(second == first)
    }

    @Test("a file lab replaces, a new lane and a removed lane are seen; only those are opened")
    func changedNewAndRemovedFilesAreReadAgain() throws {
        let tmp = try TemporaryFolder()
        let snap = try SnapshotFolderReaderTests().fixture(tmp)
        let counter = OpenCounter()
        let reader = reader(snap, counter)
        _ = try reader.read()
        counter.reset()
        try tmp.replaceLikeLab("snap/projects/demo/lanes/web", "PROJECT=demo\nLANE=web\nWAITS_FOR=nothing\nSESSION=live\nFOR_YOU=no\n")
        try tmp.write("snap/projects/demo/lanes/new", "PROJECT=demo\nLANE=new\nSESSION=none\n")
        try FileManager.default.removeItem(at: snap.appendingPathComponent("projects/demo/lanes/api"))
        let result = try reader.read()
        #expect(result.lanes.map(\.lane) == ["new", "sync", "web"])
        #expect(result.lanes.first { $0.lane == "web" }?.sessionLive == true)
        #expect(Set(counter.paths) == Set(["projects/demo/lanes/new", "projects/demo/lanes/web"].map { snap.appendingPathComponent($0).path }))
        // The removed lane's file and its waits-for date are forgotten: the memory follows the folder.
        #expect(!reader.rememberedPaths.contains(snap.appendingPathComponent("projects/demo/lanes/api").path))
        #expect(!reader.rememberedPaths.contains { $0.hasSuffix("/api/.lab/waits-for") })
        #expect(reader.rememberedPaths.contains(snap.appendingPathComponent("projects/demo/lanes/new").path))
    }

    @Test("a file edited in place, even to the same size, is read again")
    func inPlaceEditIsReadAgain() throws {
        let tmp = try TemporaryFolder()
        let snap = try SnapshotFolderReaderTests().fixture(tmp)
        let reader = reader(snap, OpenCounter())
        _ = try reader.read()
        try tmp.write("work/demo/.worktrees/sync/.lab/meta", "agent=claude\npermanent=no!\n", mode: 0o600)
        #expect(try reader.read().lanes.first { $0.lane == "sync" }?.permanent == false)
    }

    @Test("a file swapped for a link, or opened to others, after a read is refused by the gate")
    func substitutedFileGoesThroughTheGate() throws {
        let tmp = try TemporaryFolder()
        let snap = try SnapshotFolderReaderTests().fixture(tmp)
        let counter = OpenCounter()
        let reader = reader(snap, counter)
        _ = try reader.read()
        let web = snap.appendingPathComponent("projects/demo/lanes/web")
        let copy = try tmp.write("elsewhere/web", try String(contentsOf: web, encoding: .utf8))
        try FileManager.default.removeItem(at: web)
        try FileManager.default.createSymbolicLink(at: web, withDestinationURL: copy)
        chmod(snap.appendingPathComponent("projects/demo/lanes/sync").path, 0o666)
        counter.reset()
        let result = try reader.read()
        #expect(result.lanes.map(\.lane) == ["api"])
        #expect(result.refused == ["projects/demo/lanes/web": .symbolicLink, "projects/demo/lanes/sync": .writableByOthers])
        #expect(Set(counter.paths) == Set([web.path, snap.appendingPathComponent("projects/demo/lanes/sync").path]))
    }

    @Test("a snapshot folder opened to others after a read stops the read, as without the memory")
    func folderOpenedToOthersStillStopsTheRead() throws {
        let tmp = try TemporaryFolder()
        let snap = try SnapshotFolderReaderTests().fixture(tmp)
        let reader = reader(snap, OpenCounter())
        _ = try reader.read()
        chmod(snap.path, 0o777)
        defer { chmod(snap.path, 0o700) }
        #expect(throws: LanesProblem.refusedFile(path: "version", reason: .writableByOthers)) { try reader.read() }
    }

    @Test("a path already in lexical form is given back as is, any other is resolved as before")
    func lexicalShortcutAgreesWithTheResolution() {
        for path in ["/a", "/a/b", "/r/.worktrees/web/.lab/meta", "/a/...", "/a/..b/c", "/a/b."] {
            #expect(SnapshotFileGate.isLexical(path), "\(path)")
            #expect(SnapshotFileGate.lexical(path) == path)
        }
        let resolved = ["/": "/", "a/b": "/a/b", "/a/": "/a", "//a": "/a", "/a//b": "/a/b", "/a/./b": "/a/b",
                        "/a/../b": "/b", "/a/b/..": "/a", "/a/.": "/a", "/..": "/", "/a/b/../../..": "/"]
        for (path, expected) in resolved {
            #expect(!SnapshotFileGate.isLexical(path), "\(path)")
            #expect(SnapshotFileGate.lexical(path) == expected, "\(path)")
        }
    }

    @Test("a burst of folder events inside the window gives one read, and the last change is shown")
    func burstOfEventsIsCollapsed() async throws {
        let tmp = try TemporaryFolder()
        let snap = try LanesServiceTests().fixture(tmp)
        let entries = ScriptedWatcher()
        // A window far longer than the burst takes to emit: every event lands inside it.
        let service = LanesService(reader: SnapshotFolderReader(folder: snap), runner: RecordingLabRunner(), readerPID: 777,
                                   files: ScriptedWatcher(), entries: entries, exits: ScriptedExits(),
                                   pace: LanesPace(shownRead: Self.burstWindow, shownRefresh: .milliseconds(500),
                                                   hiddenRead: .seconds(30), hiddenRefresh: .seconds(30)))
        await service.start()
        try await Task.sleep(for: .milliseconds(200))
        let before = await service.folderReads
        for round in 1...50 {
            let session = round == 50 ? "live" : "none"
            try tmp.replaceLikeLab("snap/projects/demo/lanes/web", "PROJECT=demo\nLANE=web\nSESSION=\(session)\n")
            entries.emit(snap.appendingPathComponent("projects/demo/lanes").path)
        }
        let seen = await eventually(8) {
            var iterator = await service.states().makeAsyncIterator()
            return await iterator.next()?.snapshot.total.working == 1
        }
        #expect(seen)
        try await Task.sleep(for: .milliseconds(200))
        let reads = await service.folderReads - before
        #expect(reads == 1, "50 events gave \(reads) reads")
        await service.stop()
    }

    private static let burstWindow: Duration = .seconds(2)
}
