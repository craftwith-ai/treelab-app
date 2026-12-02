import Darwin
import Foundation
import Testing
@testable import CmuxAgentDeliveryCore

/// The census checks each process's identity several times per pass; the read must not walk the
/// whole process table when the system can look the process up directly (lot-02 repos-processeur).
struct ProcessBirthReaderTests {
    @Test func ownProcessIsFoundWithoutWalkingTheProcessTable() {
        var walks = 0
        let birth = ProcessBirthReader.birth(
            of: getpid(),
            directRecord: ProcessBirthReader.directRecordBirth,
            processTable: { walks += 1; return ProcessBirthReader.processTableBirth($0) }
        )
        #expect(birth != nil)
        #expect(walks == 0)
    }

    @Test func directRecordGivesTheProcessTableBirth() {
        // Both name the kernel's p_start: the faster read leaves every process identity unchanged.
        let direct = ProcessBirthReader.directRecordBirth(getpid())
        #expect(direct != nil)
        #expect(direct == ProcessBirthReader.processTableBirth(getpid()))
    }

    @Test func childProcessIsIdentifiedUntilItIsGone() throws {
        let child = Process()
        child.executableURL = URL(fileURLWithPath: "/bin/sleep")
        child.arguments = ["30"]
        try child.run()
        let pid = child.processIdentifier
        let birth = ProcessBirthReader.birth(of: pid)
        #expect(birth != nil)
        #expect(birth == ProcessBirthReader.processTableBirth(pid))
        #expect(ProcessBirthReader.directRecordBirth(pid) == birth)
        child.terminate()
        child.waitUntilExit()
        // Gone, or its PID already reused by a younger process: never the same identity.
        #expect(ProcessBirthReader.birth(of: pid) != birth)
    }

    @Test func anotherUsersProcessFallsBackToTheProcessTable() {
        // launchd runs as root: libproc hides its detailed record from other users, the table does not.
        guard geteuid() != 0 else { return }
        #expect(ProcessBirthReader.directRecordBirth(1) == nil)
        let birth = ProcessBirthReader.birth(of: 1)
        #expect(birth != nil)
        #expect(birth == ProcessBirthReader.processTableBirth(1))
    }

    @Test func invalidPIDIsNeverRead() {
        var reads = 0
        let counted: (Int32) -> ProcessBirth? = { _ in reads += 1; return nil }
        #expect(ProcessBirthReader.birth(of: 0, directRecord: counted, processTable: counted) == nil)
        #expect(ProcessBirthReader.birth(of: -1, directRecord: counted, processTable: counted) == nil)
        #expect(reads == 0)
    }
}

/// The kernel gives a process's arguments (`KERN_PROCARGS2`) only to the same effective user or to
/// root; asking for another user's would cost a process-table walk for a certain refusal.
struct ProcessArgumentsAccessTests {
    @Test func sameUserMayRead() {
        #expect(ProcessArgumentsAccess.mayRead(targetEffectiveUserID: 501, callerEffectiveUserID: 501))
    }

    @Test func anotherUserIsRefused() {
        #expect(!ProcessArgumentsAccess.mayRead(targetEffectiveUserID: 0, callerEffectiveUserID: 501))
        #expect(!ProcessArgumentsAccess.mayRead(targetEffectiveUserID: 88, callerEffectiveUserID: 501))
    }

    @Test func rootMayReadAnyUser() {
        #expect(ProcessArgumentsAccess.mayRead(targetEffectiveUserID: 501, callerEffectiveUserID: 0))
    }

    @Test func ruleGivesTheKernelsAnswer() {
        guard geteuid() != 0 else { return }
        #expect(!ProcessArgumentsAccess.mayRead(pid: 1))
        #expect(!kernelGivesArguments(of: 1))
        #expect(ProcessArgumentsAccess.mayRead(pid: getpid()))
        #expect(kernelGivesArguments(of: getpid()))
    }

    @Test func unknownProcessIsLeftToTheRead() {
        // No such process: the read itself decides and reports the race, as before.
        #expect(ProcessArgumentsAccess.mayRead(pid: Int32.max))
    }

    private func kernelGivesArguments(of pid: Int32) -> Bool {
        var mib: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid]
        var size = 0
        guard sysctl(&mib, u_int(mib.count), nil, &size, nil, 0) == 0, size > 0 else { return false }
        var buffer = [UInt8](repeating: 0, count: size)
        return buffer.withUnsafeMutableBytes { sysctl(&mib, u_int(mib.count), $0.baseAddress, &size, nil, 0) == 0 }
    }
}
