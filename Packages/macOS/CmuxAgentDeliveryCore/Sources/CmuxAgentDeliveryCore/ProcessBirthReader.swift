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

/// Reads a process's birth time without walking the whole process table when the system allows it.
///
/// `sysctl(KERN_PROC_PID)` visits every process on the Mac to answer for one, so a census that checks
/// each process's identity this way costs the square of the process count (lot-02 repos-processeur:
/// measured in its report). `proc_pidinfo(PROC_PIDTBSDINFO)` looks the process up directly and gives
/// the same `p_start`; the system grants it for this user's processes. The table walk remains only
/// for the others (root and system users), whose detailed record libproc hides.
public enum ProcessBirthReader {
    /// The birth time of the process now running under `pid`, or `nil` when there is none.
    public static func birth(of pid: Int32) -> ProcessBirth? {
        birth(of: pid, directRecord: directRecordBirth, processTable: processTableBirth)
    }

    static func birth(
        of pid: Int32,
        directRecord: (Int32) -> ProcessBirth?,
        processTable: (Int32) -> ProcessBirth?
    ) -> ProcessBirth? {
        guard pid > 0 else { return nil }
        return directRecord(pid) ?? processTable(pid)
    }

    /// libproc's record of one process, found by PID without a walk; this user's processes only.
    public static func directRecordBirth(_ pid: Int32) -> ProcessBirth? {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.stride)
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size,
              info.pbi_pid == UInt32(bitPattern: pid) else {
            return nil
        }
        return ProcessBirth(seconds: Int(info.pbi_start_tvsec), microseconds: Int(info.pbi_start_tvusec))
    }

    /// The kernel's process table entry: readable for every user, found by walking every process.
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

/// Who may read a process's arguments and environment (`KERN_PROCARGS2`): the kernel answers only
/// a caller running as the process's effective user, or root.
public enum ProcessArgumentsAccess {
    public static func mayRead(targetEffectiveUserID: UInt32, callerEffectiveUserID: UInt32) -> Bool {
        callerEffectiveUserID == 0 || targetEffectiveUserID == callerEffectiveUserID
    }

    /// False only when the kernel would refuse the read. The process's effective user comes from
    /// the short record any user may read, found without a walk; an unknown process is left to the
    /// read itself, which tells an exit from a refusal as before.
    public static func mayRead(pid: Int32) -> Bool {
        guard let target = effectiveUserID(of: pid) else { return true }
        return mayRead(targetEffectiveUserID: target, callerEffectiveUserID: geteuid())
    }

    static func effectiveUserID(of pid: Int32) -> UInt32? {
        guard pid > 0 else { return nil }
        var info = proc_bsdshortinfo()
        let size = Int32(MemoryLayout<proc_bsdshortinfo>.stride)
        guard proc_pidinfo(pid, PROC_PIDT_SHORTBSDINFO, 0, &info, size) == size,
              info.pbsi_pid == UInt32(bitPattern: pid) else {
            return nil
        }
        return info.pbsi_uid
    }
}
