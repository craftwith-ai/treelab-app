@testable import CmuxControlSocket
import Darwin
import Foundation
import Testing

@Suite("SocketTransport peer verification")
struct SocketTransportPeerTests {
    private func makeSocketPair() throws -> (Int32, Int32) {
        var fds: [Int32] = [0, 0]
        try #require(socketpair(AF_UNIX, SOCK_STREAM, 0, &fds) == 0)
        return (fds[0], fds[1])
    }

    @Test func peerProcessIDOfSelfConnectionIsOwnPid() throws {
        let transport = SocketTransport()
        let (a, b) = try makeSocketPair()
        defer {
            close(a)
            close(b)
        }
        #expect(transport.peerProcessID(of: a) == getpid())
    }

    @Test func peerHasSameUIDForSelfConnection() throws {
        let transport = SocketTransport()
        let (a, b) = try makeSocketPair()
        defer {
            close(a)
            close(b)
        }
        #expect(transport.peerHasSameUID(a))
    }

    @Test func peerAuditTokenIsAnImmutableExactProcessIdentity() throws {
        let transport = SocketTransport()
        let (a, b) = try makeSocketPair()
        defer {
            close(a)
            close(b)
        }
        let token = try #require(transport.peerAuditToken(of: a))
        #expect(token.bytes.count == SocketPeerAuditToken.byteCount)
        #expect(token.processID == getpid())
        #expect(token.processVersion != 0)
        #expect(transport.peerAuditToken(of: a) == token)
    }

    @Test func peerProcessIDFailsOnNonSocketDescriptor() {
        let transport = SocketTransport()
        let fd = open("/dev/null", O_RDONLY)
        defer { close(fd) }
        #expect(transport.peerProcessID(of: fd) == nil)
        #expect(!transport.peerHasSameUID(fd))
        #expect(transport.peerAuditToken(of: fd) == nil)
    }

    @Test func processDescendantWalk() {
        let transport = SocketTransport()
        let pid = getpid()
        #expect(transport.isProcessDescendant(pid, of: pid))
        // Our own process descends from launchd's tree root, not vice versa.
        #expect(!transport.isProcessDescendant(1, of: pid))
        #expect(transport.isProcessDescendant(pid, of: 1))
    }

    /// A process tree described by its parent links; any other PID is missing (`-1`).
    private final class ParentTable {
        let parents: [pid_t: pid_t]
        private(set) var lookups = 0

        init(_ parents: [pid_t: pid_t]) {
            self.parents = parents
        }

        func parent(of pid: pid_t) -> pid_t {
            lookups += 1
            return parents[pid] ?? -1
        }
    }

    @Test func descendantReachesItsAncestorThroughTheParentChain() {
        let tree = ParentTable([400: 300, 300: 200, 200: 1])
        #expect(SocketTransport.isProcessDescendant(400, of: 300, parentOf: tree.parent(of:)))
        #expect(SocketTransport.isProcessDescendant(400, of: 200, parentOf: tree.parent(of:)))
        #expect(SocketTransport.isProcessDescendant(400, of: 1, parentOf: tree.parent(of:)))
    }

    @Test func processOutsideTheAncestorsTreeIsNotADescendant() {
        let tree = ParentTable([400: 300, 300: 1, 500: 1, 600: 500])
        #expect(!SocketTransport.isProcessDescendant(400, of: 500, parentOf: tree.parent(of:)))
        // An ancestor is never its descendant's descendant.
        #expect(!SocketTransport.isProcessDescendant(500, of: 600, parentOf: tree.parent(of:)))
    }

    @Test func processIsItsOwnDescendantWithoutAnyLookup() {
        let tree = ParentTable([400: 300])
        #expect(SocketTransport.isProcessDescendant(400, of: 400, parentOf: tree.parent(of:)))
        #expect(tree.lookups == 0)
    }

    @Test func parentLoopEndsTheWalk() {
        // A kernel bug could link two processes to each other: the walk stops at 128 levels.
        let cycle = ParentTable([400: 300, 300: 400])
        #expect(!SocketTransport.isProcessDescendant(400, of: 200, parentOf: cycle.parent(of:)))
        #expect(cycle.lookups == 128)

        let ownParent = ParentTable([400: 400])
        #expect(!SocketTransport.isProcessDescendant(400, of: 200, parentOf: ownParent.parent(of:)))
        #expect(ownParent.lookups == 1)
    }

    @Test func missingParentEndsTheWalk() {
        let tree = ParentTable([400: 300])
        #expect(!SocketTransport.isProcessDescendant(400, of: 200, parentOf: tree.parent(of:)))
        #expect(tree.lookups == 2)
    }

    @Test func missingProcessHasNoParent() {
        // No PID reaches Int32.max on macOS: neither reader knows the process.
        #expect(SocketTransport.parentProcessID(of: Int32.max) == -1)
        #expect(SocketTransport.processTableParentProcessID(Int32.max) == -1)
        #expect(SocketTransport.shortRecordParentProcessID(Int32.max) == nil)
    }

    @Test func ownParentIsReadWithoutWalkingTheProcessTable() {
        var walks: [pid_t] = []
        let parent = SocketTransport.parentProcessID(
            of: getpid(),
            shortRecord: SocketTransport.shortRecordParentProcessID,
            processTable: { pid in
                walks.append(pid)
                return SocketTransport.processTableParentProcessID(pid)
            }
        )
        #expect(parent == getppid())
        #expect(walks.isEmpty)
    }

    @Test func shortRecordGivesTheProcessTableParentForAnyUser() {
        // Same kernel field (p_ppid) as the table walk; launchd runs as root and
        // its short record stays readable to every user.
        for pid in [getpid(), getppid(), 1] {
            let shortRecord = SocketTransport.shortRecordParentProcessID(pid)
            #expect(shortRecord != nil)
            #expect(shortRecord == SocketTransport.processTableParentProcessID(pid))
        }
        #expect(SocketTransport.shortRecordParentProcessID(getpid()) == getppid())
    }

    @Test func unreadableShortRecordFallsBackToTheProcessTable() {
        var walks: [pid_t] = []
        let parent = SocketTransport.parentProcessID(
            of: getpid(),
            shortRecord: { _ in nil },
            processTable: { pid in
                walks.append(pid)
                return SocketTransport.processTableParentProcessID(pid)
            }
        )
        #expect(parent == getppid())
        #expect(walks == [getpid()])
    }

    @Test func processStartTimeIsStableForCurrentProcess() throws {
        let transport = SocketTransport()
        let start = try #require(transport.processStartTime(of: getpid()))
        #expect(start.absoluteTime > 0)
        #expect(transport.processStartTime(of: getpid()) == start)
        #expect(transport.processStartTime(of: -1) == nil)
    }
}
