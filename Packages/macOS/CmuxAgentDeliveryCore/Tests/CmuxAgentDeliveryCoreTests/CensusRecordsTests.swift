import Testing
@testable import CmuxAgentDeliveryCore

/// A census keeps the record of a process libproc hides (other users, zombies) only once the
/// table read after every read confirms it; an unconfirmed record is dropped and counts as
/// missing unless its process exited, as a failed identity check (lot-03 repos-processeur, C2).
struct CensusRecordsTests {
    @Test func unconfirmedRecordsAreDroppedAndCountedMissingUnlessExited() {
        let confirmedKey = Self.key(11), reusedKey = Self.key(12), exitedKey = Self.key(13)
        var census = CensusRecords<String>(capacity: 4)
        census.append("own")
        census.append("confirmed", awaitingConfirmationOf: confirmedKey)
        census.append("reused", awaitingConfirmationOf: reusedKey)
        census.append("exited", awaitingConfirmationOf: exitedKey)
        census.append("own-after")
        #expect(census.awaitingKeys == [confirmedKey, reusedKey, exitedKey])

        var exitChecks: [Int] = []
        let missing = census.settle(confirmed: [confirmedKey]) { pid in
            exitChecks.append(pid)
            return pid == exitedKey.pid
        }

        #expect(census.records == ["own", "confirmed", "own-after"])
        // The reused PID is a live process: the census is incomplete. The exited one is not missing.
        #expect(missing == 1)
        #expect(exitChecks == [reusedKey.pid, exitedKey.pid])
        #expect(census.awaitingKeys.isEmpty)
    }

    @Test func nothingAwaitingLeavesTheRecordsAndCountsNothing() {
        var census = CensusRecords<Int>(capacity: 0)
        census.append(1)
        census.append(2)
        #expect(census.awaitingKeys.isEmpty)
        let missing = census.settle(confirmed: []) { _ in
            Issue.record("no exit check without a dropped record")
            return false
        }
        #expect(missing == 0)
        #expect(census.records == [1, 2])
    }

    @Test func everyRecordConfirmedKeepsTheOrder() {
        let keys = (1...3).map(Self.key)
        var census = CensusRecords<Int>(capacity: 3)
        for (value, key) in zip([30, 10, 20], keys) { census.append(value, awaitingConfirmationOf: key) }
        let missing = census.settle(confirmed: Set(keys)) { _ in false }
        #expect(missing == 0)
        #expect(census.records == [30, 10, 20])
    }

    private static func key(_ pid: Int) -> CmuxTopProcessScopeCacheKey {
        CmuxTopProcessScopeCacheKey(pid: pid, startSeconds: 1_700_000_000 + pid, startMicroseconds: 0)
    }
}
