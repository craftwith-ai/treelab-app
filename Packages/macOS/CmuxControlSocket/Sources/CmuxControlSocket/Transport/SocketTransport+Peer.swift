public import Darwin
internal import Foundation

public extension SocketTransport {
    /// The exact audit token of a connected Unix-domain-socket peer.
    ///
    /// The bytes are copied while the accepted socket still identifies its
    /// peer. Callers can later bind dynamic code-signature checks to this
    /// kernel identity instead of using a reusable PID.
    func peerAuditToken(of socket: Int32) -> SocketPeerAuditToken? {
        var token = audit_token_t()
        var tokenSize = socklen_t(MemoryLayout<audit_token_t>.size)
        let result = getsockopt(
            socket,
            SOL_LOCAL,
            LOCAL_PEERTOKEN,
            &token,
            &tokenSize
        )
        guard result == 0,
              tokenSize == MemoryLayout<audit_token_t>.size else {
            return nil
        }
        let bytes = withUnsafeBytes(of: token) { Array($0) }
        return SocketPeerAuditToken(bytes: bytes)
    }

    /// The continuous absolute process launch time for a concrete PID.
    /// `exec(2)` preserves `ri_proc_start_abstime` while PID reuse cannot.
    func processStartTime(of processID: pid_t) -> SocketPeerProcessStartTime? {
        guard processID > 0 else { return nil }
        var information = rusage_info_v0()
        let result = withUnsafeMutableBytes(
            of: &information
        ) { rawBuffer -> Int32 in
            guard let baseAddress = rawBuffer.baseAddress else { return -1 }
            // proc_pid_rusage imports as `rusage_info_t *`. Pass the concrete
            // v0 buffer through the imported opaque pointer type.
            return proc_pid_rusage(
                processID,
                RUSAGE_INFO_V0,
                baseAddress.assumingMemoryBound(to: rusage_info_t?.self)
            )
        }
        guard result == 0,
              information.ri_proc_start_abstime > 0 else {
            return nil
        }
        return SocketPeerProcessStartTime(
            absoluteTime: information.ri_proc_start_abstime
        )
    }

    /// The peer PID of a connected Unix domain socket via `LOCAL_PEERPID`.
    ///
    /// Used with ``isProcessDescendant(_:of:)`` to enforce the `cmuxOnly`
    /// access mode's ancestry check on accepted clients:
    ///
    /// ```swift
    /// if let pid = transport.peerProcessID(of: clientSocket),
    ///    !transport.isProcessDescendant(pid, of: getpid()) {
    ///     // refuse: client was not started inside cmux
    /// }
    /// ```
    /// - Parameter socket: A connected Unix domain socket descriptor.
    /// - Returns: The peer's PID, or `nil` when the lookup failed (commonly
    ///   because the peer already disconnected).
    func peerProcessID(of socket: Int32) -> pid_t? {
        var pid: pid_t = 0
        var pidSize = socklen_t(MemoryLayout<pid_t>.size)
        let result = getsockopt(socket, SOL_LOCAL, LOCAL_PEERPID, &pid, &pidSize)
        if result != 0 || pid <= 0 {
            return nil
        }
        return pid
    }

    /// Whether the socket's peer ran as the same UID as this process, via
    /// `LOCAL_PEERCRED`. Works even after the peer has disconnected (unlike
    /// `LOCAL_PEERPID`).
    ///
    /// The fallback check when ``peerProcessID(of:)`` returns `nil` because a
    /// short-lived client already disconnected; same security boundary as the
    /// socket file's 0600 permissions.
    /// - Parameter socket: A connected Unix domain socket descriptor.
    /// - Returns: `true` when the peer's effective UID matches `getuid()`.
    func peerHasSameUID(_ socket: Int32) -> Bool {
        var cred = xucred()
        var credLen = socklen_t(MemoryLayout<xucred>.size)
        let result = getsockopt(socket, SOL_LOCAL, LOCAL_PEERCRED, &cred, &credLen)
        guard result == 0 else { return false }
        return cred.cr_uid == getuid()
    }

    /// Whether `pid` is `ancestorPid` or one of its descendants, walking up
    /// each process's parent.
    ///
    /// Pairs with ``peerProcessID(of:)`` for the `cmuxOnly` ancestry check;
    /// see that symbol for a usage example.
    /// - Parameters:
    ///   - pid: The process to test.
    ///   - ancestorPid: The candidate ancestor (the cmux process).
    /// - Returns: `true` when `pid`'s parent chain reaches `ancestorPid`
    ///   within 128 levels.
    func isProcessDescendant(_ pid: pid_t, of ancestorPid: pid_t) -> Bool {
        Self.isProcessDescendant(pid, of: ancestorPid, parentOf: Self.parentProcessID(of:))
    }

    /// The ancestry walk over a parent lookup that returns `-1` for a missing
    /// process, so tests can describe any process tree.
    internal static func isProcessDescendant(
        _ pid: pid_t,
        of ancestorPid: pid_t,
        parentOf parentProcessID: (pid_t) -> pid_t
    ) -> Bool {
        var current = pid
        // Walk up to 128 levels to avoid infinite loops from kernel bugs
        for _ in 0..<128 {
            if current == ancestorPid {
                return true
            }
            if current <= 1 {
                return false
            }
            let parent = parentProcessID(current)
            if parent == current || parent < 0 {
                return false
            }
            current = parent
        }
        return false
    }

    /// The parent PID of `pid`, or `-1` when no process runs under it.
    internal static func parentProcessID(of pid: pid_t) -> pid_t {
        parentProcessID(
            of: pid,
            shortRecord: shortRecordParentProcessID,
            processTable: processTableParentProcessID
        )
    }

    /// The short record first: `sysctl(KERN_PROC_PID)` walks every process on
    /// the Mac to answer for one (lot-03 repos-processeur); the walk remains
    /// for a process whose short record cannot be read.
    internal static func parentProcessID(
        of pid: pid_t,
        shortRecord: (pid_t) -> pid_t?,
        processTable: (pid_t) -> pid_t
    ) -> pid_t {
        shortRecord(pid) ?? processTable(pid)
    }

    /// libproc's short record of one process, found by PID without a walk and
    /// readable for every user's processes; `nil` when there is none.
    internal static func shortRecordParentProcessID(_ pid: pid_t) -> pid_t? {
        guard pid > 0 else { return nil }
        var info = proc_bsdshortinfo()
        let size = Int32(MemoryLayout<proc_bsdshortinfo>.stride)
        guard proc_pidinfo(pid, PROC_PIDT_SHORTBSDINFO, 0, &info, size) == size,
              info.pbsi_pid == UInt32(bitPattern: pid) else {
            return nil
        }
        return pid_t(bitPattern: info.pbsi_ppid)
    }

    /// The parent PID of `pid` via `sysctl`, or `-1` when no process runs under it.
    internal static func processTableParentProcessID(_ pid: pid_t) -> pid_t {
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        // An absent PID still succeeds, with nothing written: not a parent of 0.
        guard sysctl(&mib, 4, &info, &size, nil, 0) == 0,
              size >= MemoryLayout<kinfo_proc>.stride,
              info.kp_proc.p_pid == pid else {
            return -1
        }
        return info.kp_eproc.e_ppid
    }
}
