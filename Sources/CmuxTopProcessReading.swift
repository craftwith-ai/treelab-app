import CmuxCore
import CmuxFoundation
import Darwin

/// Native process reads, injected so census/enrichment costs and PID races can be exercised.
protocol CmuxTopProcessReading: Sendable {
    func enumerate() -> DarwinProcessListing
    func taskInfo(for pid: Int) -> proc_taskinfo?
    func resourceUsage(for pid: Int) -> rusage_info_v4?
    func processName(pid: Int, fallback: String) -> String
    func processPath(pid: Int) -> String?
    func scope(for pid: Int, key: CmuxTopProcessScopeCacheKey) -> CmuxTopProcessScope?
    /// The scope of an exact process whose executable path was read in this pass, before the scope.
    /// A reader that remembers scopes may answer from memory while the path is unchanged.
    func scope(for pid: Int, key: CmuxTopProcessScopeCacheKey, executablePath: String?) -> CmuxTopProcessScope?
    /// Forgets remembered scopes of processes that are not in this census.
    func retainScopes(for liveKeys: Set<CmuxTopProcessScopeCacheKey>)
    func matches(pid: Int, key: CmuxTopProcessScopeCacheKey) -> Bool
    /// Like `matches`, from a direct lookup only: `.hidden` when the system hides the process's
    /// record from it (another user's process, a zombie), to be settled by `confirmHidden`.
    func identity(pid: Int, key: CmuxTopProcessScopeCacheKey) -> CmuxTopProcessIdentityCheck
    /// Of these processes found hidden after their reads, those still the same process now.
    /// One read of the process table settles them all, instead of one table walk each.
    func confirmHidden(_ keys: [CmuxTopProcessScopeCacheKey]) -> Set<CmuxTopProcessScopeCacheKey>
    /// Whether the PID no longer exists. A process that exited mid-census is
    /// absent evidence, not a gap that makes the census incomplete.
    func processHasExited(pid: Int) -> Bool
}

extension CmuxTopProcessReading {
    /// Readers without memory read every process, every time.
    func scope(for pid: Int, key: CmuxTopProcessScopeCacheKey, executablePath: String?) -> CmuxTopProcessScope? {
        scope(for: pid, key: key)
    }
    func retainScopes(for liveKeys: Set<CmuxTopProcessScopeCacheKey>) {}
    /// Readers without a cheaper lookup answer every identity from `matches`.
    func identity(pid: Int, key: CmuxTopProcessScopeCacheKey) -> CmuxTopProcessIdentityCheck {
        matches(pid: pid, key: key) ? .same : .different
    }
    func confirmHidden(_ keys: [CmuxTopProcessScopeCacheKey]) -> Set<CmuxTopProcessScopeCacheKey> {
        Set(keys.filter { matches(pid: $0.pid, key: $0) })
    }
}

/// What a direct lookup says of a listed process now.
enum CmuxTopProcessIdentityCheck: Equatable {
    /// Still the listed process.
    case same
    /// Gone, or its PID now names another process.
    case different
    /// The system hides its record from a direct lookup; only the process table can tell.
    case hidden
}
