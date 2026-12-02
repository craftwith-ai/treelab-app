/// The records of one process census, with those whose process identity only the process table can
/// tell (other users, zombies: libproc hides their record from a direct check) held until one
/// table read, made after every read of the census, confirms them.
///
/// The records and the ones awaiting confirmation live together, so a dropped record is always the
/// one that awaited: no index to keep in step with the record list.
public struct CensusRecords<Record> {
    /// The census's records, in the order they were appended.
    public private(set) var records: [Record]
    private var awaiting: [(index: Int, key: CmuxTopProcessScopeCacheKey)] = []

    /// Creates an empty census sized for `capacity` records.
    public init(capacity: Int) {
        records = []
        records.reserveCapacity(capacity)
    }

    /// The identities still to confirm, in the order their records were appended.
    public var awaitingKeys: [CmuxTopProcessScopeCacheKey] { awaiting.map(\.key) }

    /// Appends a record; with a key, the record stays only if `settle` finds that key confirmed.
    public mutating func append(_ record: Record, awaitingConfirmationOf key: CmuxTopProcessScopeCacheKey? = nil) {
        if let key { awaiting.append((records.count, key)) }
        records.append(record)
    }

    /// Keeps each awaiting record whose key is in `confirmed` and drops the others, as a failed
    /// identity check would: the PID was reused or the process exited during the census. Returns
    /// how many dropped records count as missing: those whose process has not exited (a reused PID
    /// is a live process the census could not read). Nothing awaits afterwards.
    public mutating func settle(
        confirmed: Set<CmuxTopProcessScopeCacheKey>,
        processHasExited: (Int) -> Bool
    ) -> Int {
        var dropped = Set<Int>()
        var missing = 0
        for (index, key) in awaiting where !confirmed.contains(key) {
            dropped.insert(index)
            if !processHasExited(key.pid) { missing += 1 }
        }
        awaiting.removeAll()
        if !dropped.isEmpty {
            records = records.indices.filter { !dropped.contains($0) }.map { records[$0] }
        }
        return missing
    }
}
