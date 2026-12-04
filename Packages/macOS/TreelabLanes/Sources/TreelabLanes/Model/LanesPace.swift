/// How long ``LanesService`` waits for the rest of a burst before it acts, on screen and off screen (lot 01 of lane
/// panneau-sobre, agreement of 2026-12-04, "lecteur sobre"). Each window is one-shot, armed by the first change of a
/// burst: nothing runs while nothing changes.
public struct LanesPace: Sendable, Equatable {
    /// On screen, before the snapshot folder is read again.
    public var shownRead: Duration
    /// On screen, before the lanes whose documents changed are asked again to lab.
    public var shownRefresh: Duration
    /// Off screen, before the folder is read again (it keeps the processes and dates to watch up to date).
    public var hiddenRead: Duration
    /// Off screen, before the lanes whose documents changed are asked again to lab.
    public var hiddenRefresh: Duration

    /// Creates a pace.
    /// - Parameters:
    ///   - shownRead: on screen, the folder read's window.
    ///   - shownRefresh: on screen, the lab calls' window.
    ///   - hiddenRead: off screen, the folder read's window.
    ///   - hiddenRefresh: off screen, the lab calls' window.
    public init(shownRead: Duration, shownRefresh: Duration, hiddenRead: Duration, hiddenRefresh: Duration) {
        self.shownRead = shownRead
        self.shownRefresh = shownRefresh
        self.hiddenRead = hiddenRead
        self.hiddenRefresh = hiddenRefresh
    }

    /// The app's pace.
    public static let standard = LanesPace(shownRead: .milliseconds(100), shownRefresh: .milliseconds(500),
                                           hiddenRead: .seconds(30), hiddenRefresh: .seconds(30))
}
