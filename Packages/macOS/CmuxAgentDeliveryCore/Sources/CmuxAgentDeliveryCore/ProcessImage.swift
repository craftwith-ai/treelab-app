import Darwin
public import Foundation

/// The image a process runs, as the kernel names it to an unprivileged caller.
///
/// `exec` keeps a process's PID and birth time but replaces its image, so a read taken from a
/// process is only as current as its image. The kernel names an image by its executable's path;
/// a program whose file was deleted or replaced since it started (a `node` updated under a running
/// server, for example) has no path any more, and its main executable's Mach-O UUID still names it.
/// Neither tells an `exec` of the very same file: the path never did, and the UUID does as much.
public enum ProcessImage: Hashable, Sendable {
    /// The path of the executable, as `proc_pidpath` names it.
    case path(String)
    /// The Mach-O UUID of the main executable, for a process whose path the kernel cannot name.
    case executableUUID(UUID)

    /// The image `pid` runs: `path` when the caller just read one, otherwise the executable's UUID,
    /// `nil` when the kernel names neither (exited process, another user's process, no UUID).
    public static func current(pid: Int32, path: String?) -> ProcessImage? {
        if let path { return .path(path) }
        return executableUUID(of: pid).map(ProcessImage.executableUUID)
    }

    /// The main executable's UUID from `proc_pid_rusage`, which this user may read for its own
    /// processes; an all-zero UUID (no `LC_UUID`) names nothing.
    public static func executableUUID(of pid: Int32) -> UUID? {
        guard pid > 0 else { return nil }
        var info = rusage_info_v0()
        let result = withUnsafeMutableBytes(of: &info) { rawBuffer -> Int32 in
            guard let baseAddress = rawBuffer.baseAddress else { return -1 }
            // proc_pid_rusage imports its buffer as `rusage_info_t *`: the struct's address is passed as is.
            return proc_pid_rusage(pid, RUSAGE_INFO_V0, baseAddress.assumingMemoryBound(to: rusage_info_t?.self))
        }
        guard result == 0 else { return nil }
        let uuid = UUID(uuid: info.ri_uuid)
        return uuid == UUID(uuid: (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0)) ? nil : uuid
    }
}
