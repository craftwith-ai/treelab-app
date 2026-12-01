import Foundation
import Testing

@testable import TreelabLanes

@Suite("Security by design: files")
struct SnapshotFileGateTests {
    @Test("a safe file is read")
    func safe() throws {
        let tmp = try TemporaryFolder()
        let file = try tmp.write("version", "1.8.2\n")
        #expect(try SnapshotFileGate().read(file, within: tmp.url) == "1.8.2\n")
    }

    @Test("a symbolic link is refused, even to a safe file inside the folder")
    func link() throws {
        let tmp = try TemporaryFolder()
        let target = try tmp.write("real", "x")
        let link = tmp.url.appendingPathComponent("link")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)
        #expect(throws: SnapshotFileRefusal.symbolicLink) { try SnapshotFileGate().read(link, within: tmp.url) }
    }

    @Test("a path leaving its folder is refused")
    func outside() throws {
        let tmp = try TemporaryFolder()
        let inner = try tmp.folder("inner")
        try tmp.write("secret", "x")
        let escaping = inner.appendingPathComponent("../secret")
        #expect(throws: SnapshotFileRefusal.outsideFolder) { try SnapshotFileGate().read(escaping, within: inner) }
        #expect(throws: SnapshotFileRefusal.outsideFolder) { try SnapshotFileGate().read(URL(fileURLWithPath: "/etc/hosts"), within: inner) }
    }

    @Test("a file others may write is refused (group or everyone)")
    func writable() throws {
        let tmp = try TemporaryFolder()
        let everyone = try tmp.write("a", "x", mode: 0o666)
        let group = try tmp.write("b", "x", mode: 0o664)
        #expect(throws: SnapshotFileRefusal.writableByOthers) { try SnapshotFileGate().read(everyone, within: tmp.url) }
        #expect(throws: SnapshotFileRefusal.writableByOthers) { try SnapshotFileGate().read(group, within: tmp.url) }
    }

    @Test("a folder others may write is refused")
    func writableFolder() throws {
        let tmp = try TemporaryFolder()
        let open = try tmp.folder("open", mode: 0o777)
        let file = try tmp.write("open/version", "1")
        #expect(throws: SnapshotFileRefusal.writableByOthers) { try SnapshotFileGate().read(file, within: open) }
    }

    @Test("a file of another owner is refused")
    func owner() throws {
        let tmp = try TemporaryFolder()
        let file = try tmp.write("version", "1")
        let other = SnapshotFileGate(ownerID: geteuid() &+ 1)
        #expect(throws: SnapshotFileRefusal.wrongOwner) { try other.read(file, within: tmp.url) }
    }

    @Test("a file over the ceiling is refused")
    func large() throws {
        let tmp = try TemporaryFolder()
        let file = try tmp.write("big", String(repeating: "x", count: 2_000))
        #expect(throws: SnapshotFileRefusal.tooLarge) { try SnapshotFileGate(maxBytes: 1_024).read(file, within: tmp.url) }
    }

    @Test("a pipe or a folder is not a regular file")
    func notRegular() throws {
        let tmp = try TemporaryFolder()
        let fifo = tmp.url.appendingPathComponent("fifo")
        #expect(mkfifo(fifo.path, 0o600) == 0)
        #expect(throws: SnapshotFileRefusal.notRegularFile) { try SnapshotFileGate().read(fifo, within: tmp.url) }
        let folder = try tmp.folder("dir")
        #expect(throws: SnapshotFileRefusal.notRegularFile) { try SnapshotFileGate().read(folder, within: tmp.url) }
    }
}

@Suite("Security by design: the lab program")
struct LabExecutableLocatorTests {
    func program(_ tmp: TemporaryFolder, _ name: String = "lab", mode: mode_t = 0o755) throws -> URL {
        try tmp.write(name, "#!/bin/sh\nexit 0\n", mode: mode)
    }

    @Test("a regular executable of the user, in a closed folder, is accepted; links are resolved")
    func accepted() throws {
        let tmp = try TemporaryFolder()
        let lab = try program(tmp)
        #expect(try LabExecutableLocator(candidates: [lab]).locate() == lab)
        let link = tmp.url.appendingPathComponent("current")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: lab)
        #expect(try LabExecutableLocator(candidates: [link]).locate().path == lab.path)
    }

    @Test("relative, missing, writable by others, not executable, or in an open folder: refused")
    func refused() throws {
        let tmp = try TemporaryFolder()
        let locator = LabExecutableLocator(candidates: [])
        #expect(locator.check(URL(string: "lab")!) == .failure(.notAbsolute))
        #expect(locator.check(tmp.url.appendingPathComponent("none")) == .failure(.missing))
        #expect(locator.check(try program(tmp, "w", mode: 0o777)) == .failure(.writableByOthers))
        #expect(locator.check(try program(tmp, "x", mode: 0o644)) == .failure(.notExecutable))
        _ = try tmp.folder("open", mode: 0o777)
        #expect(locator.check(try program(tmp, "open/lab")) == .failure(.folderWritableByOthers))
        #expect(locator.check(try tmp.folder("dir")) == .failure(.notRegularFile))
        #expect(LabExecutableLocator(candidates: [try program(tmp, "y")], ownerID: geteuid() &+ 1).check(try program(tmp, "y")) == .failure(.wrongOwner))
    }

    @Test("no candidate: lab is unavailable, each reason named")
    func unavailable() throws {
        let tmp = try TemporaryFolder()
        let locator = LabExecutableLocator(candidates: [tmp.url.appendingPathComponent("none")])
        #expect(throws: LanesProblem.self) { try locator.locate() }
    }
}

@Suite("Security by design: arguments")
struct LabCommandTests {
    @Test("names that could become options or paths are refused")
    func names() {
        for bad in ["", "-rf", "--reader", "a b", "$(x)", "a;b", "../x", ".hidden", "p/q", "a/../b", String(repeating: "a", count: 101), "é"] {
            #expect(LabName(bad) == nil, "\(bad) must be refused")
        }
        for good in ["essai-fork", "lot.1_a", "A9"] { #expect(LabName(good) != nil) }
    }

    @Test("every command is a list of arguments")
    func arguments() throws {
        let p = try #require(LabName("demo"))
        let l = try #require(LabName("api"))
        #expect(LabCommand.snapshot(readerPID: 42, project: nil, lane: nil).arguments == ["app", "snapshot", "--reader", "42"])
        #expect(LabCommand.snapshot(readerPID: 42, project: p, lane: l).arguments == ["app", "snapshot", "--reader", "42", "demo", "api"])
    }

    @Test("a real lab program receives the arguments as a list, untouched, and an empty standard input")
    func argumentsReachLabUntouched() async throws {
        let tmp = try TemporaryFolder()
        let record = tmp.url.appendingPathComponent("argv")
        let input = tmp.url.appendingPathComponent("stdin")
        // The fake lab writes each argument it receives, NUL-terminated, and what came on its standard input.
        let lab = try tmp.write("lab", "#!/bin/sh\nfor a in \"$@\"; do printf '%s\\0' \"$a\"; done > '\(record.path)'\ncat > '\(input.path)'\necho OK\n", mode: 0o755)
        let command = LabCommand.snapshot(readerPID: 42, project: try #require(LabName("demo")), lane: try #require(LabName("lot.1_a")))
        let output = try await ProcessLabCommandRunner(executable: lab).run(command)
        #expect(output.status == 0)
        #expect(output.standardOutput == "OK\n")
        let recorded = try Data(contentsOf: record).split(separator: 0).map { String(decoding: $0, as: UTF8.self) }
        #expect(recorded == ["app", "snapshot", "--reader", "42", "demo", "lot.1_a"])
        #expect(try Data(contentsOf: input).isEmpty)
    }

    @Test("a lab in a folder named with spaces, $(…), backquotes, ; and quotes runs directly, never through a shell")
    func neverAShell() async throws {
        let tmp = try TemporaryFolder()
        let record = tmp.url.appendingPathComponent("argv")
        // Harmless if a shell ever reads it: any shell (quoted or not) breaks this path and lab is not found.
        let hostile = "go on $(echo x); `echo y` \"quoted\" 'single' && z"
        let lab = try tmp.write("\(hostile)/lab", "#!/bin/sh\nfor a in \"$@\"; do printf '%s\\0' \"$a\"; done > '\(record.path)'\necho OK\n", mode: 0o755)
        let output = try await ProcessLabCommandRunner(executable: lab).run(.snapshot(readerPID: 42, project: nil, lane: nil))
        #expect(output.status == 0)
        #expect(output.standardOutput == "OK\n")
        let recorded = try Data(contentsOf: record).split(separator: 0).map { String(decoding: $0, as: UTF8.self) }
        #expect(recorded == ["app", "snapshot", "--reader", "42"])
    }

    @Test("lab's refusal is read in one line")
    func refusal() {
        let output = LabCommandOutput(status: 1, standardOutput: "", standardError: "note\nlab: ERROR lab ginkgo answer is the voice of the user — nothing sent\n")
        #expect(output.refusal == "lab ginkgo answer is the voice of the user — nothing sent")
        #expect(LabCommandOutput(status: 3, standardOutput: "", standardError: "").refusal == "exit 3")
    }

    @Test("a command that never ends is stopped at its deadline")
    func timeout() async throws {
        let tmp = try TemporaryFolder()
        let lab = try tmp.write("lab", "#!/bin/sh\nexec sleep 30\n", mode: 0o755)
        let started = ContinuousClock.now
        await #expect(throws: LanesProblem.self) {
            _ = try await ProcessLabCommandRunner(executable: lab, timeout: .milliseconds(300))
                .run(.snapshot(readerPID: 1, project: LabName("p"), lane: LabName("l")))
        }
        #expect(ContinuousClock.now - started < .seconds(10))
    }
}

@Suite("Unknown lab versions")
struct LabVersionGateTests {
    @Test("major 1 is read, anything else refused with its value")
    func versions() throws {
        #expect(try LabVersionGate().check("1.8.2\n") == "1.8.2")
        #expect(throws: LanesProblem.unknownLabVersion("2.0.0")) { try LabVersionGate().check("2.0.0") }
        #expect(throws: LanesProblem.unknownLabVersion("")) { try LabVersionGate().check(nil) }
        #expect(throws: LanesProblem.unknownLabVersion("abc")) { try LabVersionGate().check("abc") }
    }
}

@Suite("Demo mode runs no program")
struct DemoLabRunnerTests {
    @Test("the reader declaration is accepted, for every lane or one, and nothing is executed")
    func demo() async throws {
        let runner = DemoLabRunner()
        for command in [LabCommand.snapshot(readerPID: 1, project: nil, lane: nil),
                        .snapshot(readerPID: 1, project: LabName("p"), lane: LabName("l"))] {
            let output = try await runner.run(command)
            #expect(output.status == 0 && output.standardOutput.isEmpty && output.standardError.isEmpty)
        }
    }
}

@Suite("Security by design: sources")
struct SourceGuardTests {
    private static let package = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

    private func sources(_ target: String) throws -> String {
        let folder = Self.package.appendingPathComponent("Sources/\(target)")
        let files = try FileManager.default.subpathsOfDirectory(atPath: folder.path).filter { $0.hasSuffix(".swift") }
        #expect(!files.isEmpty)
        return try files.map { try String(contentsOf: folder.appendingPathComponent($0), encoding: .utf8) }.joined(separator: "\n")
    }

    @Test("the lanes brain keeps 0 socket")
    func brain() throws {
        #expect(try !sources("TreelabLanes").contains("socket("))
    }

    @Test("the engine's screens write no price: the offer lives in the private app")
    func noPriceLiteral() throws {
        let text = try sources("TreelabLanesUI")
        for literal in ["\"39\"", "\"390\"", " 39 ", " 390 ", "39 €", "390 €", "€", "3900", "39000", "Decimal(39", "Decimal(390"] {
            #expect(!text.contains(literal), "TreelabLanesUI: \(literal)")
        }
    }
}
