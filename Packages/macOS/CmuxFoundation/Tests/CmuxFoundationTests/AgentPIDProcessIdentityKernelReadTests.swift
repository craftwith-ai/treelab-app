import Darwin
import Testing
@testable import CmuxFoundation

/// Agent identities are checked for every watched process on each pass; the read must not walk the
/// whole process table when the system can look the process up directly (lot-02 repos-processeur).
struct AgentPIDProcessIdentityKernelReadTests {
    @Test func ownProcessIsReadWithoutWalkingTheProcessTable() {
        var walks: [pid_t] = []
        let record = AgentPIDProcessIdentity.kernelRecord(
            pid: getpid(),
            directRecord: AgentPIDProcessIdentity.directKernelRecord,
            processTable: { pid in
                walks.append(pid)
                return AgentPIDProcessIdentity.processTableKernelRecord(pid)
            }
        )
        #expect(record != nil)
        #expect(walks.isEmpty)
    }

    @Test func directRecordGivesTheProcessTableEntry() {
        // Both name the kernel's p_start, p_ppid and p_stat: the faster read leaves every identity,
        // ancestry and liveness answer unchanged.
        for pid in [getpid(), getppid()] {
            let direct = AgentPIDProcessIdentity.directKernelRecord(pid)
            #expect(direct != nil)
            #expect(direct == AgentPIDProcessIdentity.processTableKernelRecord(pid))
        }
        let own = AgentPIDProcessIdentity.directKernelRecord(getpid())
        #expect(own?.parentPID == getppid())
        #expect(own?.hasExited == false)
    }

    @Test func anotherUsersProcessFallsBackToTheProcessTable() throws {
        // launchd runs as root: libproc hides its detailed record from other users, the table does not.
        guard geteuid() != 0 else { return }
        #expect(AgentPIDProcessIdentity.directKernelRecord(1) == nil)
        let table = try #require(AgentPIDProcessIdentity.processTableKernelRecord(1))
        let snapshot = try #require(AgentPIDProcessIdentity.processSnapshot(pid: 1))
        #expect(snapshot.identity == AgentPIDProcessIdentity(
            pid: 1,
            startSeconds: table.startSeconds,
            startMicroseconds: table.startMicroseconds
        ))
        #expect(snapshot.parentPID == table.parentPID)
        #expect(AgentPIDProcessIdentity(pid: 1) == snapshot.identity)
        #expect(!AgentPIDProcessIdentity.hasExitedWithoutReaping(pid: 1))
    }

    @Test func unreapedChildReadsAsExited() throws {
        let child = try spawnTrue()
        // Exited, not reaped: WNOWAIT leaves the zombie in place.
        var info = siginfo_t()
        #expect(waitid(P_PID, id_t(child), &info, WEXITED | WNOWAIT) == 0)
        defer { _ = waitpid(child, nil, 0) }

        #expect(AgentPIDProcessIdentity.hasExitedWithoutReaping(pid: child))
        #expect(AgentPIDProcessIdentity(pid: child) == nil)
        #expect(AgentPIDProcessIdentity.processSnapshot(pid: child) == nil)
        #expect(AgentPIDProcessIdentity.processTableKernelRecord(child)?.hasExited == true)
        // When libproc answers for a zombie, it says so as the table does.
        #expect(AgentPIDProcessIdentity.directKernelRecord(child)?.hasExited != false)
    }

    @Test func liveChildMatchesTheProcessTable() throws {
        let child = try spawnSleep()
        defer {
            kill(child, SIGKILL)
            _ = waitpid(child, nil, 0)
        }
        let table = try #require(AgentPIDProcessIdentity.processTableKernelRecord(child))
        #expect(AgentPIDProcessIdentity.directKernelRecord(child) == table)
        #expect(table.parentPID == getpid())
        #expect(!table.hasExited)
        let snapshot = try #require(AgentPIDProcessIdentity.processSnapshot(pid: child))
        #expect(snapshot.parentPID == getpid())
        #expect(snapshot.identity.startSeconds == table.startSeconds)
        #expect(snapshot.identity.startMicroseconds == table.startMicroseconds)
        #expect(!AgentPIDProcessIdentity.hasExitedWithoutReaping(pid: child))
    }

    @Test func invalidPIDIsNeverRead() {
        var reads = 0
        let counted: (pid_t) -> AgentPIDProcessIdentity.KernelRecord? = { _ in
            reads += 1
            return nil
        }
        #expect(AgentPIDProcessIdentity.kernelRecord(pid: 0, directRecord: counted, processTable: counted) == nil)
        #expect(AgentPIDProcessIdentity.kernelRecord(pid: -1, directRecord: counted, processTable: counted) == nil)
        #expect(reads == 0)
        #expect(AgentPIDProcessIdentity(pid: 0) == nil)
        #expect(!AgentPIDProcessIdentity.hasExitedWithoutReaping(pid: 0))
    }

    @Test func absentProcessIsAnsweredWithoutWalkingTheProcessTable() {
        // Session indexes ask for every recorded PID, most from sessions long gone (lot-03).
        var walks: [pid_t] = []
        let live = AgentPIDProcessIdentity.KernelRecord(
            startSeconds: 1, startMicroseconds: 2, parentPID: 1, hasExited: false
        )
        let record = AgentPIDProcessIdentity.runningRecord(
            pid: 4_242,
            directRead: { _ in .absent },
            processTable: { pid in
                walks.append(pid)
                return live
            }
        )
        #expect(record == nil)
        #expect(walks.isEmpty)
    }

    @Test func refusedProcessIsAnsweredByTheProcessTable() {
        var walks: [pid_t] = []
        let live = AgentPIDProcessIdentity.KernelRecord(
            startSeconds: 1, startMicroseconds: 2, parentPID: 1, hasExited: false
        )
        let exited = AgentPIDProcessIdentity.KernelRecord(
            startSeconds: 1, startMicroseconds: 2, parentPID: 1, hasExited: true
        )
        let running = AgentPIDProcessIdentity.runningRecord(
            pid: 7,
            directRead: { _ in .refused },
            processTable: { pid in
                walks.append(pid)
                return live
            }
        )
        let zombie = AgentPIDProcessIdentity.runningRecord(
            pid: 8,
            directRead: { _ in .refused },
            processTable: { _ in exited }
        )
        #expect(running == live)
        #expect(walks == [7])
        #expect(zombie == nil)
    }

    @Test func directReadTellsAbsenceFromRefusal() throws {
        // What the kernel answers on this Mac, checked by a C probe in lot-03: ESRCH for no
        // process and for a zombie, EPERM for another user's process.
        #expect(AgentPIDProcessIdentity.directRead(Int32.max) == .absent)
        #expect(AgentPIDProcessIdentity.directRead(0) == .absent)
        if geteuid() != 0 {
            #expect(AgentPIDProcessIdentity.directRead(1) == .refused)
        }
        guard case .record(let own) = AgentPIDProcessIdentity.directRead(getpid()) else {
            Issue.record("own process unreadable")
            return
        }
        #expect(own.parentPID == getppid())

        let child = try spawnTrue()
        var info = siginfo_t()
        #expect(waitid(P_PID, id_t(child), &info, WEXITED | WNOWAIT) == 0)
        defer { _ = waitpid(child, nil, 0) }
        #expect(AgentPIDProcessIdentity.directRead(child) == .absent)
        // The zombie is still seen as exited: that question keeps the table walk.
        #expect(AgentPIDProcessIdentity.hasExitedWithoutReaping(pid: child))
        #expect(AgentPIDProcessIdentity.processSnapshot(pid: child) == nil)
    }

    @Test func missingProcessHasNoRecord() {
        // No PID reaches Int32.max on macOS.
        #expect(AgentPIDProcessIdentity.directKernelRecord(Int32.max) == nil)
        #expect(AgentPIDProcessIdentity.processTableKernelRecord(Int32.max) == nil)
        #expect(AgentPIDProcessIdentity(pid: Int32.max) == nil)
        #expect(!AgentPIDProcessIdentity.hasExitedWithoutReaping(pid: Int32.max))
    }

    // Presence checks ask, for every PID recorded by a session hook, whether nothing runs
    // under it any more; most are long gone (lot-02 panneau-sobre).
    @Test func vanishedPIDIsGoneWithoutWalkingTheProcessTable() {
        var walks: [pid_t] = []
        let live = AgentPIDProcessIdentity.KernelRecord(
            startSeconds: 1, startMicroseconds: 2, parentPID: 1, hasExited: false
        )
        let gone = AgentPIDProcessIdentity.hasExitedOrVanished(
            pid: 4_242,
            directRead: { _ in .absent },
            processTable: { pid in
                walks.append(pid)
                return live
            }
        )
        #expect(gone)
        #expect(walks.isEmpty)
    }

    @Test func refusedPIDIsJudgedByOneTableRead() {
        var walks: [pid_t] = []
        func gone(_ entry: AgentPIDProcessIdentity.KernelRecord?) -> Bool {
            AgentPIDProcessIdentity.hasExitedOrVanished(
                pid: 7,
                directRead: { _ in .refused },
                processTable: { pid in
                    walks.append(pid)
                    return entry
                }
            )
        }
        let zombie = AgentPIDProcessIdentity.KernelRecord(
            startSeconds: 1, startMicroseconds: 2, parentPID: 1, hasExited: true
        )
        let live = AgentPIDProcessIdentity.KernelRecord(
            startSeconds: 1, startMicroseconds: 2, parentPID: 1, hasExited: false
        )
        #expect(gone(zombie))
        #expect(!gone(live))
        // The table no longer lists it: left to the caller's probe, as before.
        #expect(!gone(nil))
        #expect(walks == [7, 7, 7])
    }

    @Test func ownProcessIsJudgedByItsDirectRecord() {
        var walks = 0
        func gone(_ record: AgentPIDProcessIdentity.KernelRecord) -> Bool {
            AgentPIDProcessIdentity.hasExitedOrVanished(
                pid: 9,
                directRead: { _ in .record(record) },
                processTable: { _ in
                    walks += 1
                    return nil
                }
            )
        }
        #expect(!gone(.init(startSeconds: 1, startMicroseconds: 2, parentPID: 1, hasExited: false)))
        #expect(gone(.init(startSeconds: 1, startMicroseconds: 2, parentPID: 1, hasExited: true)))
        #expect(walks == 0)
    }

    @Test func invalidPIDIsNeverJudgedGone() {
        var reads = 0
        for pid: pid_t in [0, -1] {
            let gone = AgentPIDProcessIdentity.hasExitedOrVanished(
                pid: pid,
                directRead: { _ in
                    reads += 1
                    return .absent
                },
                processTable: { _ in
                    reads += 1
                    return nil
                }
            )
            #expect(!gone)
        }
        #expect(reads == 0)
    }

    @Test func kernelAnswersMatchTheRule() throws {
        #expect(!AgentPIDProcessIdentity.hasExitedOrVanished(pid: getpid()))
        if geteuid() != 0 {
            // launchd, another user's process: read from the table, running.
            #expect(!AgentPIDProcessIdentity.hasExitedOrVanished(pid: 1))
        }
        let sleeper = try spawnSleep()
        #expect(!AgentPIDProcessIdentity.hasExitedOrVanished(pid: sleeper))
        kill(sleeper, SIGKILL)
        var info = siginfo_t()
        #expect(waitid(P_PID, id_t(sleeper), &info, WEXITED | WNOWAIT) == 0)
        // Exited, not reaped: a zombie.
        #expect(AgentPIDProcessIdentity.hasExitedOrVanished(pid: sleeper))
        _ = waitpid(sleeper, nil, 0)
        // Reaped: no process at all.
        #expect(AgentPIDProcessIdentity.hasExitedOrVanished(pid: sleeper))
    }

    private struct SpawnFailure: Error {
        let code: Int32
    }

    private func spawnTrue() throws -> pid_t {
        try spawn(["/usr/bin/true"])
    }

    private func spawnSleep() throws -> pid_t {
        try spawn(["/bin/sleep", "30"])
    }

    /// Spawns a direct child this test reaps itself, so its zombie stays observable.
    private func spawn(_ arguments: [String]) throws -> pid_t {
        var pid: pid_t = 0
        let argv: [UnsafeMutablePointer<CChar>?] = arguments.map { strdup($0) } + [nil]
        defer { argv.forEach { free($0) } }
        let environment: [UnsafeMutablePointer<CChar>?] = [nil]
        let result = posix_spawn(&pid, arguments[0], nil, nil, argv, environment)
        guard result == 0 else { throw SpawnFailure(code: result) }
        return pid
    }
}
