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

    /// Processes libproc hides (other users, zombies) come from one read of the process table
    /// for this capture, not from one walk of the whole table each.
    func enumerate() -> DarwinProcessListing {
        let table = ProcessTableLookup()
        return DarwinProcessEnumerator(hiddenRecord: { table.entry($0)?.bsdInfo }).capture()
    }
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
            // A failed read is not kept whether it was a refusal or a race: telling them apart
            // would only cost an identity check, a table walk for a hidden process.
            return switch CmuxTopProcessSnapshot.cmuxScopeRead(
                for: pid, expectedCacheKey: key, tellingRefusalFromRace: false
            ) {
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
    func identity(pid: Int, key: CmuxTopProcessScopeCacheKey) -> CmuxTopProcessIdentityCheck {
        guard pid > 0, pid <= Int(Int32.max) else { return .different }
        guard let birth = ProcessBirthReader.directRecordBirth(Int32(pid)) else { return .hidden }
        return CmuxTopProcessScopeCacheKey(
            pid: pid, startSeconds: birth.seconds, startMicroseconds: birth.microseconds
        ) == key ? .same : .different
    }
    /// Read after the hidden processes' data: a PID and birth time still in the table prove the
    /// data came from that process. An unreadable table falls back to a walk per process.
    func confirmHidden(_ keys: [CmuxTopProcessScopeCacheKey]) -> Set<CmuxTopProcessScopeCacheKey> {
        guard !keys.isEmpty else { return [] }
        let table = ProcessTableLookup()
        return Set(keys.filter { key in
            guard key.pid > 0, key.pid <= Int(Int32.max),
                  let birth = table.entry(Int32(key.pid))?.birth else { return false }
            return birth.seconds == key.startSeconds && birth.microseconds == key.startMicroseconds
        })
    }
    func processHasExited(pid: Int) -> Bool {
        guard pid > 0, pid <= Int(Int32.max) else { return false }
        return PIDPresence.current(pid: pid_t(pid)) == .absent
    }
}
