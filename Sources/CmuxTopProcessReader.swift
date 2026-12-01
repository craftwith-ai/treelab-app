import CmuxCore
import CmuxFoundation
import Darwin
import Foundation
import os

/// One debug line per census that reads scopes; nothing is formatted unless it is streamed.
private let processCensusLogger = Logger(subsystem: Bundle.main.bundleIdentifier ?? "", category: "ProcessCensus")

/// Scope of each process, remembered per exact identity (PID, birth time) and executable path.
typealias CmuxTopProcessScopeMemo = ProcessIdentityMemo<CmuxTopProcessScopeCacheKey, CmuxTopProcessScope?>

/// Darwin reader for the current process's fixed host and effective user scope.
struct CmuxTopProcessReader: CmuxTopProcessReading {
    /// Shared by every census of one service; `nil` reads every process's arguments each census.
    let scopeMemo: CmuxTopProcessScopeMemo?

    init(scopeMemo: CmuxTopProcessScopeMemo? = nil) { self.scopeMemo = scopeMemo }

    func enumerate() -> DarwinProcessListing { DarwinProcessEnumerator().capture() }
    func taskInfo(for pid: Int) -> proc_taskinfo? { CmuxTopProcessSnapshot.taskInfo(for: pid) }
    func resourceUsage(for pid: Int) -> rusage_info_v4? { CmuxTopProcessSnapshot.resourceUsage(for: pid) }
    func processName(pid: Int, fallback: String) -> String {
        CmuxTopProcessSnapshot.processName(pid: pid, fallback: fallback)
    }
    func processPath(pid: Int) -> String? { CmuxTopProcessSnapshot.processPath(pid: pid) }
    func scope(for pid: Int, key: CmuxTopProcessScopeCacheKey) -> CmuxTopProcessScope? {
        guard case .resolved(let value) = CmuxTopProcessSnapshot.cmuxScopeProbe(
            for: pid, expectedCacheKey: key
        ) else { return nil }
        return value
    }
    /// Reads a process's arguments once while it stays the same: exec keeps the PID and its
    /// birth time but replaces the executable, so the path read before the scope guards the
    /// memory. Only a completed read is kept, absence included; a denied read or an exit/reuse
    /// race is read again by the next census, so a transient failure never hides a scope.
    func scope(for pid: Int, key: CmuxTopProcessScopeCacheKey, executablePath: String?) -> CmuxTopProcessScope? {
        guard let scopeMemo else { return scope(for: pid, key: key) }
        return scopeMemo.value(for: key, executablePath: executablePath) {
            // The kernel refuses another user's arguments: asking would only cost a process-table
            // walk to tell the refusal from a race. Not kept, so a change of user is seen next time.
            guard Int32(exactly: pid).map(ProcessArgumentsAccess.mayRead(pid:)) ?? true else { return .transient(nil) }
            return switch CmuxTopProcessSnapshot.cmuxScopeRead(for: pid, expectedCacheKey: key) {
            case .read(let value): .lasting(value)
            case .denied, .raced: .transient(nil)
            }
        }
    }
    /// Ends a census that read scopes: forgets processes that are gone, then reports the reads
    /// counter, whose difference between two lines is what that census still had to read.
    /// `log stream --level debug --predicate 'category == "ProcessCensus"'` shows it.
    func retainScopes(for liveKeys: Set<CmuxTopProcessScopeCacheKey>) {
        guard let scopeMemo else { return }
        scopeMemo.retain(only: liveKeys)
        processCensusLogger.debug(
            "scope census: reads=\(scopeMemo.readCount, privacy: .public) remembered=\(scopeMemo.count, privacy: .public) live=\(liveKeys.count, privacy: .public)"
        )
    }
    func matches(pid: Int, key: CmuxTopProcessScopeCacheKey) -> Bool {
        CmuxTopProcessSnapshot.processMatchesKey(pid, key)
    }
    func processHasExited(pid: Int) -> Bool {
        guard pid > 0, pid <= Int(Int32.max) else { return false }
        return PIDPresence.current(pid: pid_t(pid)) == .absent
    }
}
