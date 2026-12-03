import Darwin
import Testing
@testable import CmuxControlSocket

/// The `cmuxOnly` ancestry check stays bound to the process the socket accepted.
@Suite struct SocketAcceptedPeerTests {
    private static func time(_ value: UInt64) -> SocketPeerProcessStartTime {
        SocketPeerProcessStartTime(absoluteTime: value)
    }

    /// Reads that return `times` in order, then the last one again.
    private final class Reads: @unchecked Sendable {
        private var times: [SocketPeerProcessStartTime?]
        init(_ times: [SocketPeerProcessStartTime?]) { self.times = times }
        func next(_: pid_t) -> SocketPeerProcessStartTime? {
            times.count > 1 ? times.removeFirst() : times[0]
        }
    }

    @Test func theAcceptedDescendantIsAdmitted() {
        #expect(SocketAcceptedPeer.isDescendant(
            300,
            acceptedStartTime: Self.time(10),
            currentStartTime: { _ in Self.time(10) },
            peerHasSameUID: true,
            isDescendant: { _ in true }
        ))
    }

    @Test func aDescendantThatReusedTheAcceptedPIDIsRefused() {
        #expect(!SocketAcceptedPeer.isDescendant(
            300,
            acceptedStartTime: Self.time(10),
            currentStartTime: { _ in Self.time(11) },
            peerHasSameUID: true,
            isDescendant: { _ in true }
        ))
    }

    @Test func aPIDReusedDuringTheAncestryWalkIsRefused() {
        let reads = Reads([Self.time(10), Self.time(11)])
        #expect(!SocketAcceptedPeer.isDescendant(
            300,
            acceptedStartTime: Self.time(10),
            currentStartTime: reads.next,
            peerHasSameUID: true,
            isDescendant: { _ in true }
        ))
    }

    @Test func aPeerReadableAtAcceptThenUnreadableIsRefused() {
        #expect(!SocketAcceptedPeer.isDescendant(
            300,
            acceptedStartTime: Self.time(10),
            currentStartTime: { _ in nil },
            peerHasSameUID: true,
            isDescendant: { _ in true }
        ))
    }

    /// `sudo cmux` run in one of the app's terminals: a root peer's launch time is unreadable to
    /// the app at accept and later alike, and its ancestry still decides.
    @Test func aPeerOfAnotherUserUnreadableAtBothReadsKeepsItsAncestryVerdict() {
        #expect(SocketAcceptedPeer.isDescendant(
            300,
            acceptedStartTime: nil,
            currentStartTime: { _ in nil },
            peerHasSameUID: false,
            isDescendant: { _ in true }
        ))
        #expect(!SocketAcceptedPeer.isDescendant(
            300,
            acceptedStartTime: nil,
            currentStartTime: { _ in nil },
            peerHasSameUID: false,
            isDescendant: { _ in false }
        ))
    }

    /// A live peer of the app's user always has a readable launch time: unreadable at accept means
    /// it was already gone, and a root process that later takes its PID (the `login` of one of the
    /// app's terminals, unreadable as well) must not pass as that peer.
    @Test func aSameUserPeerUnreadableAtAcceptIsRefused() {
        #expect(!SocketAcceptedPeer.isDescendant(
            300,
            acceptedStartTime: nil,
            currentStartTime: { _ in nil },
            peerHasSameUID: true,
            isDescendant: { _ in true }
        ))
    }

    @Test func aPeerUnreadableAtAcceptThenReadableIsRefused() {
        #expect(!SocketAcceptedPeer.isDescendant(
            300,
            acceptedStartTime: nil,
            currentStartTime: { _ in Self.time(10) },
            peerHasSameUID: true,
            isDescendant: { _ in true }
        ))
    }

    @Test func theAcceptedPeerOutsideTheTreeIsRefused() {
        #expect(!SocketAcceptedPeer.isDescendant(
            300,
            acceptedStartTime: Self.time(10),
            currentStartTime: { _ in Self.time(10) },
            peerHasSameUID: true,
            isDescendant: { _ in false }
        ))
    }

    /// The live reader on this test process: its launch time is readable and stable.
    @Test func theLiveReaderSeesThisProcessUnchanged() throws {
        let transport = SocketTransport()
        let accepted = try #require(transport.processStartTime(of: getpid()))
        #expect(SocketAcceptedPeer.isDescendant(
            getpid(),
            acceptedStartTime: accepted,
            currentStartTime: { transport.processStartTime(of: $0) },
            peerHasSameUID: true,
            isDescendant: { _ in true }
        ))
    }
}
