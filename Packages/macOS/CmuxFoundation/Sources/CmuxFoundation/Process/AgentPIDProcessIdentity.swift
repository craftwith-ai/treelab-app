public import Darwin

/// The agent pidprocess identity exposed to the host application.
public struct AgentPIDProcessIdentity: Equatable, Hashable, Sendable {
    /// The pid exposed to the host application.
    public let pid: pid_t
    /// The start seconds exposed to the host application.
    public let startSeconds: Int64
    /// The start microseconds exposed to the host application.
    public let startMicroseconds: Int64

    /// Creates a AgentPIDProcessIdentity with the supplied values.
    public init(pid: pid_t, startSeconds: Int64, startMicroseconds: Int64) {
        self.pid = pid
        self.startSeconds = startSeconds
        self.startMicroseconds = startMicroseconds
    }

    /// Reads a live process's birth timestamp, which distinguishes it from a
    /// later process that reused the same PID.
    ///
    /// Looks the process up directly with `proc_pidinfo` first, and walks the
    /// process table with `sysctl` only when libproc refuses: it refuses any
    /// process whose effective UID differs from ours — including the root
    /// `login` that heads every terminal's process group. `sysctl` reports the
    /// same timestamp for those, so an unreadable identity means the process
    /// is gone rather than merely privileged. When libproc answers that there
    /// is no such process — also its answer for a zombie — nothing is walked.
    ///
    /// `sysctl` also still describes a process that exited but has not been
    /// reaped. Zombies are rejected explicitly so a readable identity keeps
    /// meaning the process is running — callers such as session restore treat
    /// it as proof the agent is still alive.
    public init?(pid: pid_t) {
        guard let snapshot = Self.processSnapshot(pid: pid) else { return nil }
        self = snapshot.identity
    }

    /// Whether this process generation started strictly before `other`.
    public func started(before other: AgentPIDProcessIdentity) -> Bool {
        (startSeconds, startMicroseconds) < (other.startSeconds, other.startMicroseconds)
    }

    /// Reads identity and ancestry from one kernel snapshot so callers do not
    /// accidentally combine a reused pid with metadata from different process
    /// generations. Zombies are rejected just as in `init?(pid:)`.
    public static func processSnapshot(
        pid: pid_t
    ) -> (identity: AgentPIDProcessIdentity, parentPID: pid_t)? {
        guard let entry = runningRecord(pid: pid) else { return nil }
        return (
            identity: AgentPIDProcessIdentity(
                pid: pid,
                startSeconds: entry.startSeconds,
                startMicroseconds: entry.startMicroseconds
            ),
            parentPID: entry.parentPID
        )
    }

    /// Whether the process has exited but has not yet been reaped.
    ///
    /// A zombie still holds a process-table row and still accepts signals, so
    /// `kill(pid, 0)` cannot distinguish it from a running process. It runs no
    /// code and can own no resources, so callers weighing whether a PID might
    /// still hold something read it as gone.
    public static func hasExitedWithoutReaping(pid: pid_t) -> Bool {
        kernelRecord(pid: pid)?.hasExited ?? false
    }

    /// Whether nothing runs under the PID any more: a zombie, or no process at all.
    ///
    /// `false` names a process that may still run, or another user's process the
    /// process table no longer describes: the caller's own probe then decides.
    ///
    /// Presence checks ask this for every PID a session hook recorded, most of them
    /// long gone, so libproc's `ESRCH` is answered without walking the process table
    /// (lot-02 panneau-sobre); only another user's process is looked up there.
    public static func hasExitedOrVanished(pid: pid_t) -> Bool {
        hasExitedOrVanished(pid: pid, directRead: directRead, processTable: processTableKernelRecord)
    }

    static func hasExitedOrVanished(
        pid: pid_t,
        directRead: (pid_t) -> DirectRead,
        processTable: (pid_t) -> KernelRecord?
    ) -> Bool {
        guard pid > 0 else { return false }
        switch directRead(pid) {
        case .record(let direct):
            return direct.hasExited
        case .absent:
            // ESRCH: no process, or a zombie. Nothing runs under the PID either way.
            return true
        case .refused:
            return processTable(pid)?.hasExited ?? false
        }
    }

    /// What the kernel keeps of one process: birth, parent and liveness.
    struct KernelRecord: Equatable {
        let startSeconds: Int64
        let startMicroseconds: Int64
        let parentPID: pid_t
        let hasExited: Bool
    }

    /// One read, shared so a second reader cannot drift into different
    /// privilege or liveness behavior. The direct lookup answers this user's
    /// processes; `sysctl(KERN_PROC_PID)` walks every process on the Mac to
    /// answer for one, so it remains only for the others (lot-03 repos-processeur).
    static func kernelRecord(pid: pid_t) -> KernelRecord? {
        kernelRecord(pid: pid, directRecord: directKernelRecord, processTable: processTableKernelRecord)
    }

    static func kernelRecord(
        pid: pid_t,
        directRecord: (pid_t) -> KernelRecord?,
        processTable: (pid_t) -> KernelRecord?
    ) -> KernelRecord? {
        guard pid > 0 else { return nil }
        return directRecord(pid) ?? processTable(pid)
    }

    /// The record of a running process, `nil` for a zombie or no process.
    ///
    /// Session indexes ask this for every recorded PID, most of them from
    /// sessions long gone (lot-03 repos-processeur).
    static func runningRecord(pid: pid_t) -> KernelRecord? {
        runningRecord(pid: pid, directRead: directRead, processTable: processTableKernelRecord)
    }

    static func runningRecord(
        pid: pid_t,
        directRead: (pid_t) -> DirectRead,
        processTable: (pid_t) -> KernelRecord?
    ) -> KernelRecord? {
        guard pid > 0 else { return nil }
        let record: KernelRecord?
        switch directRead(pid) {
        case .record(let direct):
            record = direct
        case .absent:
            // No process, or a zombie: neither is running, so the walk could
            // only confirm the same answer.
            return nil
        case .refused:
            record = processTable(pid)
        }
        guard let record, !record.hasExited else { return nil }
        return record
    }

    /// What a direct lookup by PID learned.
    enum DirectRead: Equatable {
        /// This user's process, read without a walk.
        case record(KernelRecord)
        /// No running process under the PID: libproc answers `ESRCH` both
        /// when there is none and for a zombie (lot-03 repos-processeur).
        case absent
        /// libproc refused: another user's process, which only the process
        /// table describes.
        case refused
    }

    /// libproc's detailed record, found by PID without a walk.
    static func directRead(_ pid: pid_t) -> DirectRead {
        guard pid > 0 else { return .absent }
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.stride)
        errno = 0
        let result = proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size)
        guard result == size, info.pbi_pid == UInt32(bitPattern: pid) else {
            return errno == ESRCH ? .absent : .refused
        }
        return .record(KernelRecord(
            startSeconds: Int64(info.pbi_start_tvsec),
            startMicroseconds: Int64(info.pbi_start_tvusec),
            parentPID: pid_t(bitPattern: info.pbi_ppid),
            hasExited: info.pbi_status == UInt32(SZOMB)
        ))
    }

    /// libproc's detailed record, found by PID without a walk; `nil` for
    /// another user's process, for a zombie and for no process.
    static func directKernelRecord(_ pid: pid_t) -> KernelRecord? {
        guard case .record(let record) = directRead(pid) else { return nil }
        return record
    }

    /// The process table entry, found by walking every process on the Mac.
    static func processTableKernelRecord(_ pid: pid_t) -> KernelRecord? {
        guard pid > 0 else { return nil }
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        guard sysctl(&mib, UInt32(mib.count), &info, &size, nil, 0) == 0,
              size > 0,
              info.kp_proc.p_pid == pid else {
            return nil
        }
        let started = info.kp_proc.p_un.__p_starttime
        return KernelRecord(
            startSeconds: Int64(started.tv_sec),
            startMicroseconds: Int64(started.tv_usec),
            parentPID: pid_t(info.kp_eproc.e_ppid),
            hasExited: info.kp_proc.p_stat == Int8(SZOMB)
        )
    }
}
