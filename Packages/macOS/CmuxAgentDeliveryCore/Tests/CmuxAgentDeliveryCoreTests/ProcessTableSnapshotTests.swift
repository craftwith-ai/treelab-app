import Darwin
import Foundation
import Testing
@testable import CmuxAgentDeliveryCore

/// A census meets ~500 processes whose record libproc hides (other users, zombies). Walking the
/// whole process table for each of them made the census cost the square of the process count;
/// one read of the table must answer for all of them (lot-03 repos-processeur).
struct ProcessTableSnapshotTests {
    @Test func oneTableReadAnswersEveryLookupOfAPass() {
        var tableReads = 0
        var walks = 0
        let lookup = ProcessTableLookup(
            readTable: { tableReads += 1; return ProcessTableSnapshot.read() },
            readOne: { walks += 1; return ProcessTableSnapshot.walkingEntry($0) }
        )
        let pids: [Int32] = [1, getpid(), getppid(), 1, getpid()]
        let entries = pids.map(lookup.entry)
        #expect(entries.allSatisfy { $0 != nil })
        #expect(tableReads == 1)
        #expect(walks == 0)
        #expect(lookup.tableReads == 1)
    }

    @Test func entryGivesTheKernelRecordOfTheProcess() throws {
        let table = try #require(ProcessTableSnapshot.read())
        let own = try #require(table.entry(getpid()))
        #expect(own.pid == getpid())
        #expect(own.parentPID == getppid())
        #expect(own.processGroupID == getpgrp())
        #expect(own.effectiveUserID == geteuid())
        #expect(!own.isZombie)
        #expect(own.birth == ProcessBirthReader.directRecordBirth(getpid()))
        #expect(own.birth == ProcessBirthReader.processTableBirth(getpid()))
        #expect(table.birth(of: getpid()) == own.birth)
        // launchd: root's process, hidden from libproc's direct lookup, present in the table.
        let launchd = try #require(table.entry(1))
        #expect(launchd.effectiveUserID == 0)
        #expect(launchd.birth == ProcessBirthReader.processTableBirth(1))
        #expect(table.count > 10)
    }

    @Test func bsdInfoCarriesTheFieldsTheEnumeratorReads() throws {
        let table = try #require(ProcessTableSnapshot.read())
        let info = try #require(table.entry(getpid())).bsdInfo
        var direct = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.stride)
        #expect(proc_pidinfo(getpid(), PROC_PIDTBSDINFO, 0, &direct, size) == size)
        #expect(info.pbi_pid == direct.pbi_pid)
        #expect(info.pbi_ppid == direct.pbi_ppid)
        #expect(info.pbi_pgid == direct.pbi_pgid)
        #expect(info.e_tpgid == direct.e_tpgid)
        #expect(info.e_tdev == direct.e_tdev)
        #expect(info.pbi_start_tvsec == direct.pbi_start_tvsec)
        #expect(info.pbi_start_tvusec == direct.pbi_start_tvusec)
        #expect(Self.name(info.pbi_comm) == Self.name(direct.pbi_comm))
    }

    @Test func zombieIsListedAsZombieAndGoneAfterReaping() throws {
        var pid: pid_t = 0
        let spawned = "/usr/bin/true".withCString { path -> Int32 in
            var argv: [UnsafeMutablePointer<CChar>?] = [strdup(path), nil]
            defer { argv.forEach { free($0) } }
            return posix_spawn(&pid, path, nil, nil, &argv, environ)
        }
        try #require(spawned == 0)
        // Not reaped yet: once it has exited, the kernel keeps it as a zombie.
        var zombie: ProcessTableEntry?
        for _ in 0..<200 {
            zombie = ProcessTableSnapshot.read()?.entry(pid)
            if zombie?.isZombie == true { break }
            usleep(10_000)
        }
        #expect(zombie?.isZombie == true)
        #expect(zombie?.parentPID == getpid())
        var status: Int32 = 0
        #expect(waitpid(pid, &status, 0) == pid)
        #expect(ProcessTableSnapshot.read()?.entry(pid)?.birth != zombie?.birth)
    }

    @Test func absentPIDHasNoEntryAndNoFallbackWalk() {
        var walks = 0
        let lookup = ProcessTableLookup(
            readTable: { ProcessTableSnapshot(entries: [:]) },
            readOne: { walks += 1; return ProcessTableSnapshot.walkingEntry($0) }
        )
        // Absent from a table read after the listing: the process exited, nothing to walk for.
        #expect(lookup.entry(getpid()) == nil)
        #expect(walks == 0)
    }

    @Test func unreadableTableFallsBackToOneWalkPerProcess() {
        var tableReads = 0
        var walks = 0
        let lookup = ProcessTableLookup(
            readTable: { tableReads += 1; return nil },
            readOne: { walks += 1; return ProcessTableSnapshot.walkingEntry($0) }
        )
        #expect(lookup.entry(getpid())?.pid == getpid())
        #expect(lookup.entry(1)?.pid == 1)
        // The failed read is not retried within the pass; no process is lost.
        #expect(tableReads == 1)
        #expect(walks == 2)
    }

    @Test func tableThatGrewBetweenSizingAndReadIsReadAgainWithRoom() throws {
        let stride = MemoryLayout<kinfo_proc>.stride
        var sizings = 0
        var reads = 0
        var processes = 3
        let records = try #require(ProcessTableSnapshot.readRecords { buffer, length in
            guard let buffer else {
                sizings += 1
                length = processes * stride
                return 0
            }
            reads += 1
            if reads == 1 {
                // A burst of processes was born after the sizing: more than the room given.
                processes = 400
            }
            guard length >= processes * stride else { return ENOMEM }
            let typed = buffer.bindMemory(to: kinfo_proc.self, capacity: processes)
            for index in 0..<processes {
                var record = kinfo_proc()
                record.kp_proc.p_pid = pid_t(index + 1)
                typed[index] = record
            }
            length = processes * stride
            return 0
        })
        #expect(records.count == 400)
        #expect(sizings == 2)
        #expect(reads == 2)
    }

    @Test func confirmedKeepsOnlyProcessesStillTheSameAfterTheirReads() throws {
        let own = try #require(ProcessTableSnapshot.read()?.entry(getpid()))
        var walks = 0
        // The table read after the census's reads: the parent is no longer in it.
        let lookup = ProcessTableLookup(
            readTable: { ProcessTableSnapshot(entries: [own.pid: own]) },
            readOne: { walks += 1; return ProcessTableSnapshot.walkingEntry($0) }
        )
        let same = Self.key(Int(own.pid), own.birth, secondsOffset: 0)
        // Same PID, another birth: the PID was reused during the census, the record is dropped.
        let reused = Self.key(Int(own.pid), own.birth, secondsOffset: -1)
        // Absent from the table read after the data: the process exited during the census.
        let exited = Self.key(Int(getppid()), own.birth, secondsOffset: 0)
        let outOfRange = [Self.key(0, own.birth, secondsOffset: 0), Self.key(Int(Int32.max) + 1, own.birth, secondsOffset: 0)]
        #expect(lookup.confirmed([same, reused, exited] + outOfRange) == [same])
        #expect(lookup.tableReads == 1)
        #expect(walks == 0)
    }

    @Test func confirmedFallsBackToAWalkPerProcessWhenTheTableIsUnreadable() throws {
        let own = try #require(ProcessTableSnapshot.walkingEntry(getpid()))
        var walks = 0
        let lookup = ProcessTableLookup(
            readTable: { nil },
            readOne: { walks += 1; return ProcessTableSnapshot.walkingEntry($0) }
        )
        let same = Self.key(Int(own.pid), own.birth, secondsOffset: 0)
        let reused = Self.key(Int(own.pid), own.birth, secondsOffset: -1)
        #expect(lookup.confirmed([same, reused]) == [same])
        #expect(walks == 2)
        #expect(lookup.confirmed([]).isEmpty)
    }

    private static func key(_ pid: Int, _ birth: ProcessBirth, secondsOffset: Int) -> CmuxTopProcessScopeCacheKey {
        CmuxTopProcessScopeCacheKey(pid: pid, startSeconds: birth.seconds + secondsOffset, startMicroseconds: birth.microseconds)
    }

    private static func name<T>(_ tuple: T) -> String {
        withUnsafeBytes(of: tuple) { bytes in
            String(decoding: bytes.prefix { $0 != 0 }, as: UTF8.self)
        }
    }
}
