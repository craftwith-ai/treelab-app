import Darwin

/// A process's birth time as the kernel keeps it (`p_start`): with the PID, the process's exact identity.
public struct ProcessBirth: Hashable, Sendable {
    public let seconds: Int
    public let microseconds: Int

    public init(seconds: Int, microseconds: Int) {
        self.seconds = seconds
        self.microseconds = microseconds
    }
}

/// Reads a process's birth time. Red-first stub (lot-02): always walks the process table.
public enum ProcessBirthReader {
    public static func birth(of pid: Int32) -> ProcessBirth? {
        birth(of: pid, directRecord: directRecordBirth, processTable: processTableBirth)
    }

    static func birth(
        of pid: Int32,
        directRecord: (Int32) -> ProcessBirth?,
        processTable: (Int32) -> ProcessBirth?
    ) -> ProcessBirth? {
        processTable(pid)
    }

    static func directRecordBirth(_ pid: Int32) -> ProcessBirth? { nil }

    static func processTableBirth(_ pid: Int32) -> ProcessBirth? {
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        var process = kinfo_proc()
        var length = MemoryLayout<kinfo_proc>.stride
        guard sysctl(&mib, u_int(mib.count), &process, &length, nil, 0) == 0,
              length >= MemoryLayout<kinfo_proc>.stride,
              process.kp_proc.p_pid == pid else {
            return nil
        }
        let start = process.kp_proc.p_un.__p_starttime
        return ProcessBirth(seconds: Int(start.tv_sec), microseconds: Int(start.tv_usec))
    }
}

/// Who may read a process's arguments and environment. Red-first stub (lot-02): always yes.
public enum ProcessArgumentsAccess {
    public static func mayRead(targetEffectiveUserID: UInt32, callerEffectiveUserID: UInt32) -> Bool { true }

    public static func mayRead(pid: Int32) -> Bool { true }
}
