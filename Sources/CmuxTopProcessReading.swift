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
}
