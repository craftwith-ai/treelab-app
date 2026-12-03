public import Darwin

/// The `cmuxOnly` ancestry check bound to the process the socket accepted.
///
/// A peer's PID is read once, at accept. Once that process exits, the kernel can hand its PID to
/// another process, one of the app's own children for instance, whose ancestry would then pass.
/// The launch time read at accept tells the two apart: `exec` keeps it, PID reuse changes it.
public enum SocketAcceptedPeer {
    /// Whether `peerProcessID` is still the process the socket accepted and descends from the app.
    ///
    /// The launch time is read again before and after the ancestry walk and must equal the one
    /// read at accept both times, so a PID reused before or during the walk is refused. A launch
    /// time unreadable at accept and at both reads leaves the verdict to the ancestry walk only for
    /// a peer of another user (a root peer, `sudo cmux` in one of the app's terminals); one readable
    /// at a single read refuses. A live peer of the app's user always has a readable launch time,
    /// so one unreadable at accept was already gone and is refused before any read: a root process
    /// that later takes its PID (the `login` of one of the app's terminals) must not pass as it.
    ///
    /// - Parameters:
    ///   - peerProcessID: The PID read at accept.
    ///   - acceptedStartTime: Its launch time read at accept, `nil` when it was unreadable.
    ///   - currentStartTime: Reads a PID's launch time now, `nil` when it is unreadable.
    ///   - peerHasSameUID: Whether the peer runs as the app's user (credentials read at connect).
    ///   - isDescendant: The ancestry walk.
    public static func isDescendant(
        _ peerProcessID: pid_t,
        acceptedStartTime: SocketPeerProcessStartTime?,
        currentStartTime: (pid_t) -> SocketPeerProcessStartTime?,
        peerHasSameUID: Bool,
        isDescendant: (pid_t) -> Bool
    ) -> Bool {
        if acceptedStartTime == nil && peerHasSameUID { return false }
        guard currentStartTime(peerProcessID) == acceptedStartTime,
              isDescendant(peerProcessID) else { return false }
        // The walk read the PID again: it must still be the process that connected.
        return currentStartTime(peerProcessID) == acceptedStartTime
    }
}
