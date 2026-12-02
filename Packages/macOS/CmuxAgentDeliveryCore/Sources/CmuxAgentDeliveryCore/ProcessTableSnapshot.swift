public import Darwin

/// One process of the kernel's process table: the public fields any user may read.
public struct ProcessTableEntry: Hashable, Sendable {
    public let pid: Int32
    public let parentPID: Int32
    public let processGroupID: Int32
    public let terminalProcessGroupID: Int32
    public let terminalDevice: Int32
    /// With the PID, the process's exact identity (`p_start`).
    public let birth: ProcessBirth
    /// The short command name the kernel keeps (`p_comm`).
    public let name: String
    public let isZombie: Bool
    public let effectiveUserID: UInt32

    init?(_ record: kinfo_proc) {
        let start = record.kp_proc.p_un.__p_starttime
        guard record.kp_proc.p_pid > 0, start.tv_sec >= 0, start.tv_usec >= 0 else { return nil }
        pid = record.kp_proc.p_pid
        parentPID = max(0, record.kp_eproc.e_ppid)
        processGroupID = max(0, record.kp_eproc.e_pgid)
        terminalProcessGroupID = max(0, record.kp_eproc.e_tpgid)
        terminalDevice = record.kp_eproc.e_tdev
        birth = ProcessBirth(seconds: Int(start.tv_sec), microseconds: Int(start.tv_usec))
        name = withUnsafeBytes(of: record.kp_proc.p_comm) { bytes in
            String(decoding: bytes.prefix { $0 != 0 }, as: UTF8.self)
        }
        isZombie = record.kp_proc.p_stat == CChar(SZOMB)
        effectiveUserID = record.kp_eproc.e_ucred.cr_uid
    }

    /// The record the process enumerator keeps for a process libproc hides: exactly the fields
    /// its per-process fallback copied from the table (topology, birth, name), nothing more.
    public var bsdInfo: proc_bsdinfo {
        var info = proc_bsdinfo()
        info.pbi_pid = UInt32(bitPattern: pid)
        info.pbi_ppid = UInt32(bitPattern: parentPID)
        info.pbi_pgid = UInt32(bitPattern: processGroupID)
        info.e_tpgid = UInt32(bitPattern: terminalProcessGroupID)
        info.e_tdev = UInt32(bitPattern: terminalDevice)
        info.pbi_start_tvsec = UInt64(birth.seconds)
        info.pbi_start_tvusec = UInt64(birth.microseconds)
        withUnsafeMutableBytes(of: &info.pbi_comm) { destination in
            let bytes = Array(name.utf8.prefix(destination.count - 1))
            destination.copyBytes(from: bytes)
        }
        return info
    }
}

/// The whole kernel process table, read at once.
///
/// `sysctl(KERN_PROC_PID)` walks every process on the Mac to answer for one (~71 µs here with
/// ~2,900 processes): a census that asked it for each process libproc hides (other users,
/// zombies) paid the square of the process count (lot-02 repos-processeur, its report).
/// `KERN_PROC_ALL` walks the table once and returns every entry: one read serves a whole pass.
public struct ProcessTableSnapshot: Sendable {
    public let entries: [Int32: ProcessTableEntry]

    public init(entries: [Int32: ProcessTableEntry]) { self.entries = entries }

    public var count: Int { entries.count }

    /// Reads the whole table, or `nil` when the system refuses it.
    public static func read() -> ProcessTableSnapshot? {
        guard let records = readRecords({ buffer, length in
            var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_ALL]
            return sysctl(&mib, u_int(mib.count), buffer, &length, nil, 0) == 0 ? 0 : errno
        }) else { return nil }
        var entries: [Int32: ProcessTableEntry] = [:]
        entries.reserveCapacity(records.count)
        for record in records {
            if let entry = ProcessTableEntry(record) { entries[entry.pid] = entry }
        }
        return ProcessTableSnapshot(entries: entries)
    }

    /// Sizes then reads the table. Processes born between the two calls can outgrow the buffer
    /// (`ENOMEM`): it is sized again, with room, a bounded number of times.
    /// - Parameter call: the `sysctl` call; returns 0 or an `errno` value.
    static func readRecords(
        _ call: (_ buffer: UnsafeMutableRawPointer?, _ length: inout Int) -> Int32
    ) -> [kinfo_proc]? {
        let stride = MemoryLayout<kinfo_proc>.stride
        for _ in 0..<4 {
            var length = 0
            guard call(nil, &length) == 0, length > 0 else { return nil }
            let capacity = length / stride + length / stride / 8 + 32
            var records = [kinfo_proc](repeating: kinfo_proc(), count: capacity)
            var filled = capacity * stride
            let result = records.withUnsafeMutableBytes { call($0.baseAddress, &filled) }
            if result == 0 { return Array(records.prefix(min(capacity, filled / stride))) }
            guard result == ENOMEM else { return nil }
        }
        return nil
    }

    /// One process's entry by the per-process walk: the fallback when the whole table is unreadable.
    public static func walkingEntry(_ pid: Int32) -> ProcessTableEntry? {
        guard pid > 0 else { return nil }
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        var record = kinfo_proc()
        var length = MemoryLayout<kinfo_proc>.stride
        guard sysctl(&mib, u_int(mib.count), &record, &length, nil, 0) == 0,
              length >= MemoryLayout<kinfo_proc>.stride,
              record.kp_proc.p_pid == pid else { return nil }
        return ProcessTableEntry(record)
    }

    public func entry(_ pid: Int32) -> ProcessTableEntry? { entries[pid] }

    public func birth(of pid: Int32) -> ProcessBirth? { entries[pid]?.birth }
}

/// Reads the process table at most once, on first need, for one census pass.
///
/// A process absent from a table read after the listing has exited: no walk is made for it.
/// When the table cannot be read at all, each lookup falls back to the per-process walk, so no
/// process is ever lost. One pass on one thread: not shared between passes.
public final class ProcessTableLookup {
    private let readTable: () -> ProcessTableSnapshot?
    private let readOne: (Int32) -> ProcessTableEntry?
    private var snapshot: ProcessTableSnapshot?
    private var attempted = false
    /// How many times this pass read the whole table (0 or 1).
    public private(set) var tableReads = 0

    public convenience init() {
        self.init(readTable: ProcessTableSnapshot.read, readOne: ProcessTableSnapshot.walkingEntry)
    }

    init(readTable: @escaping () -> ProcessTableSnapshot?, readOne: @escaping (Int32) -> ProcessTableEntry?) {
        self.readTable = readTable
        self.readOne = readOne
    }

    public func entry(_ pid: Int32) -> ProcessTableEntry? {
        if !attempted {
            attempted = true
            tableReads += 1
            snapshot = readTable()
        }
        if let snapshot { return snapshot.entry(pid) }
        return readOne(pid)
    }

    /// Of these processes, read while the system hid their record from a direct lookup, those
    /// still the same process: same PID and birth in the table read now, after their data, which
    /// proves the data came from them (a PID and birth time never name two processes). A PID
    /// reused or gone during the census is left out, as a failed identity check would.
    public func confirmed(_ keys: [CmuxTopProcessScopeCacheKey]) -> Set<CmuxTopProcessScopeCacheKey> {
        Set(keys.filter { key in
            guard key.pid > 0, let pid = Int32(exactly: key.pid), let birth = entry(pid)?.birth else { return false }
            return birth == ProcessBirth(seconds: key.startSeconds, microseconds: key.startMicroseconds)
        })
    }
}
