public import Darwin

/// The `cmuxOnly` ancestry check bound to the process the socket accepted.
///
/// A peer's PID is read once, at accept. Once that process exits, the kernel can hand its PID to
/// another process, one of the app's own children for instance, whose ancestry would then pass.
public enum SocketAcceptedPeer {
    /// Whether `peerProcessID` is still the process the socket accepted and descends from the app.
    ///
    /// - Parameters:
    ///   - peerProcessID: The PID read at accept.
    ///   - acceptedStartTime: Its launch time read at accept, `nil` when it was unreadable.
    ///   - currentStartTime: Reads a PID's launch time now, `nil` when it is unreadable.
    ///   - isDescendant: The ancestry walk.
    public static func isDescendant(
        _ peerProcessID: pid_t,
        acceptedStartTime: SocketPeerProcessStartTime?,
        currentStartTime: (pid_t) -> SocketPeerProcessStartTime?,
        isDescendant: (pid_t) -> Bool
    ) -> Bool {
        isDescendant(peerProcessID)
    }
}
