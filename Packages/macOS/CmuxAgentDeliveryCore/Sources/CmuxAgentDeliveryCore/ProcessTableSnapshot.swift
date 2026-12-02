public import Darwin

/// One process of the kernel's process table: the public fields any user may read.
public struct ProcessTableEntry: Hashable, Sendable {
    public let pid: Int32
    public let parentPID: Int32
    public let processGroupID: Int32
    public let terminalProcessGroupID: Int32
    public let terminalDevice: Int32
    public let birth: ProcessBirth
    public let name: String
    public let isZombie: Bool
    public let effectiveUserID: UInt32

    /// The record the process enumerator keeps for a process libproc hides.
    public var bsdInfo: proc_bsdinfo { proc_bsdinfo() }
}

/// The whole kernel process table, read at once (red stub, lot-03).
public struct ProcessTableSnapshot: Sendable {
    public let entries: [Int32: ProcessTableEntry]

    public init(entries: [Int32: ProcessTableEntry]) { self.entries = entries }

    public var count: Int { 0 }

    public static func read() -> ProcessTableSnapshot? { nil }

    static func readRecords(
        _ call: (_ buffer: UnsafeMutableRawPointer?, _ length: inout Int) -> Int32
    ) -> [kinfo_proc]? { nil }

    public static func walkingEntry(_ pid: Int32) -> ProcessTableEntry? { nil }

    public func entry(_ pid: Int32) -> ProcessTableEntry? { nil }

    public func birth(of pid: Int32) -> ProcessBirth? { nil }

    public func isSame(pid: Int32, birth: ProcessBirth) -> Bool { false }
}

/// Reads the table at most once for one census pass (red stub, lot-03).
public final class ProcessTableLookup {
    public private(set) var tableReads = 0

    public convenience init() {
        self.init(readTable: ProcessTableSnapshot.read, readOne: ProcessTableSnapshot.walkingEntry)
    }

    init(readTable: @escaping () -> ProcessTableSnapshot?, readOne: @escaping (Int32) -> ProcessTableEntry?) {}

    public func entry(_ pid: Int32) -> ProcessTableEntry? { nil }
}
