import Foundation
import Testing
@testable import CmuxAgentDeliveryCore

struct ProcessIdentityMemoTests {
    struct Identity: Hashable, Sendable {
        let pid: Int
        let birth: Int
    }

    typealias Memo = ProcessIdentityMemo<Identity, String?>

    /// Counts reads so a test sees exactly which lookups reached the process.
    final class Reader {
        var reads = 0
        var next: ProcessIdentityMemoRead<String?> = .lasting("surface-a")
        func read() -> ProcessIdentityMemoRead<String?> {
            reads += 1
            return next
        }
    }

    @Test func unchangedProcessIsReadOnce() {
        let memo = Memo()
        let reader = Reader()
        let shell = Identity(pid: 501, birth: 10)
        #expect(memo.value(for: shell, executablePath: "/bin/zsh", read: reader.read) == "surface-a")
        reader.next = .lasting("must not be read")
        #expect(memo.value(for: shell, executablePath: "/bin/zsh", read: reader.read) == "surface-a")
        #expect(reader.reads == 1)
        #expect(memo.readCount == 1)
    }

    @Test func newAndReusedPIDsAreRead() {
        let memo = Memo()
        let reader = Reader()
        _ = memo.value(for: Identity(pid: 501, birth: 10), executablePath: "/bin/zsh", read: reader.read)
        reader.next = .lasting(nil)
        #expect(memo.value(for: Identity(pid: 502, birth: 10), executablePath: "/bin/zsh", read: reader.read) == nil)
        reader.next = .lasting("surface-b")
        // Same PID, another birth: the PID was reused by another process.
        #expect(memo.value(for: Identity(pid: 501, birth: 11), executablePath: "/bin/zsh", read: reader.read) == "surface-b")
        #expect(reader.reads == 3)
    }

    @Test func execIntoAnotherExecutableIsRead() {
        let memo = Memo()
        let reader = Reader()
        let child = Identity(pid: 700, birth: 20)
        // A forked child still runs its parent's image (no scope) until it execs.
        reader.next = .lasting(nil)
        #expect(memo.value(for: child, executablePath: "/Applications/Treelab.app/Contents/MacOS/Treelab", read: reader.read) == nil)
        reader.next = .lasting("surface-a")
        #expect(memo.value(for: child, executablePath: "/usr/bin/login", read: reader.read) == "surface-a")
        #expect(memo.value(for: child, executablePath: "/usr/bin/login", read: reader.read) == "surface-a")
        #expect(reader.reads == 2)
    }

    @Test func unknownExecutablePathIsAlwaysRead() {
        let memo = Memo()
        let reader = Reader()
        let process = Identity(pid: 800, birth: 30)
        _ = memo.value(for: process, executablePath: nil, read: reader.read)
        _ = memo.value(for: process, executablePath: nil, read: reader.read)
        #expect(reader.reads == 2)
        #expect(memo.count == 0)
    }

    // A program whose file was deleted or replaced since it started has no path: the kernel still
    // names its image by the Mach-O UUID of its main executable, which another image changes.
    static let nodeA = ProcessImage.executableUUID(UUID(uuidString: "181D6759-0000-4000-8000-000000000001")!)
    static let nodeB = ProcessImage.executableUUID(UUID(uuidString: "02C588B2-0000-4000-8000-000000000002")!)

    @Test func pathlessProcessIsRememberedByItsExecutableUUID() {
        let memo = Memo()
        let reader = Reader()
        let node = Identity(pid: 810, birth: 31)
        #expect(memo.value(for: node, image: Self.nodeA, read: reader.read) == "surface-a")
        reader.next = .lasting("must not be read")
        #expect(memo.value(for: node, image: Self.nodeA, read: reader.read) == "surface-a")
        #expect(reader.reads == 1)
        #expect(memo.count == 1)
    }

    @Test func pathlessExecIntoAnotherImageIsRead() {
        let memo = Memo()
        let reader = Reader()
        let node = Identity(pid: 820, birth: 32)
        _ = memo.value(for: node, image: Self.nodeA, read: reader.read)
        reader.next = .lasting("surface-b")
        #expect(memo.value(for: node, image: Self.nodeB, read: reader.read) == "surface-b")
        #expect(memo.value(for: node, image: Self.nodeB, read: reader.read) == "surface-b")
        #expect(reader.reads == 2)
    }

    @Test func imageNamedOtherwiseIsRead() {
        let memo = Memo()
        let reader = Reader()
        let process = Identity(pid: 830, birth: 33)
        // Named by UUID, then by a path (exec of a file that exists), then by UUID again:
        // each change of how the kernel names the image is a possible exec, so a new read.
        _ = memo.value(for: process, image: Self.nodeA, read: reader.read)
        _ = memo.value(for: process, image: .path("/opt/node/bin/node"), read: reader.read)
        _ = memo.value(for: process, image: Self.nodeA, read: reader.read)
        #expect(reader.reads == 3)
        // The path entry point is the same memory as a path image.
        reader.next = .lasting("surface-z")
        _ = memo.value(for: process, image: .path("/bin/zsh"), read: reader.read)
        reader.next = .lasting("must not be read")
        #expect(memo.value(for: process, executablePath: "/bin/zsh", read: reader.read) == "surface-z")
        #expect(reader.reads == 4)
    }

    @Test func unknownImageIsAlwaysRead() {
        let memo = Memo()
        let reader = Reader()
        let process = Identity(pid: 840, birth: 34)
        _ = memo.value(for: process, image: nil, read: reader.read)
        _ = memo.value(for: process, image: nil, read: reader.read)
        #expect(reader.reads == 2)
        #expect(memo.count == 0)
    }

    @Test func transientReadIsNotRemembered() {
        let memo = Memo()
        let reader = Reader()
        let process = Identity(pid: 900, birth: 40)
        reader.next = .transient(nil)
        #expect(memo.value(for: process, executablePath: "/bin/sleep", read: reader.read) == nil)
        reader.next = .lasting("surface-c")
        #expect(memo.value(for: process, executablePath: "/bin/sleep", read: reader.read) == "surface-c")
        #expect(memo.value(for: process, executablePath: "/bin/sleep", read: reader.read) == "surface-c")
        #expect(reader.reads == 2)
    }

    @Test func retainKeepsOnlyLiveProcesses() {
        let memo = Memo()
        let reader = Reader()
        let live = Identity(pid: 1, birth: 1)
        let exited = Identity(pid: 2, birth: 2)
        _ = memo.value(for: live, executablePath: "/bin/zsh", read: reader.read)
        _ = memo.value(for: exited, executablePath: "/bin/zsh", read: reader.read)
        #expect(memo.count == 2)
        memo.retain(only: [live])
        #expect(memo.count == 1)
        _ = memo.value(for: live, executablePath: "/bin/zsh", read: reader.read)
        _ = memo.value(for: exited, executablePath: "/bin/zsh", read: reader.read)
        #expect(reader.reads == 3)
    }
}
