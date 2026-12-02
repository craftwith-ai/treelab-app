import Darwin
import Foundation
import Testing
@testable import CmuxAgentDeliveryCore

/// The image a process runs, as the kernel names it to this user without a privileged call.
struct ProcessImageTests {
    static func kernelPath(of pid: Int32) -> String? {
        var buffer = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
        let length = proc_pidpath(pid, &buffer, UInt32(buffer.count))
        return length > 0 ? String(cString: buffer) : nil
    }

    @Test func runningProcessWithAPathIsNamedByIt() throws {
        let path = try #require(Self.kernelPath(of: getpid()))
        #expect(ProcessImage.current(pid: getpid(), path: path) == .path(path))
    }

    @Test func executableUUIDIsReadAndStable() {
        let first = ProcessImage.executableUUID(of: getpid())
        #expect(first != nil)
        #expect(first == ProcessImage.executableUUID(of: getpid()))
    }

    @Test func absentProcessHasNoImage() {
        #expect(ProcessImage.executableUUID(of: Int32.max) == nil)
        #expect(ProcessImage.current(pid: Int32.max, path: nil) == nil)
        #expect(ProcessImage.executableUUID(of: 0) == nil)
    }

    /// A program whose file is deleted while it runs keeps running with no path the kernel can
    /// name; its main executable's UUID still names the image, the same UUID as before deletion.
    @Test func deletedExecutableIsNamedByItsUUID() throws {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("process-image-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let copy = folder.appendingPathComponent("sleep")
        try FileManager.default.copyItem(atPath: "/bin/sleep", toPath: copy.path)
        let process = Process()
        process.executableURL = copy
        process.arguments = ["30"]
        try process.run()
        defer { process.terminate(); process.waitUntilExit() }
        let pid = process.processIdentifier
        // The kernel names the real path (`/private/var/…`), which Foundation's resolution shortens.
        let realPath = try #require(realpath(copy.path, nil).map { pointer in
            defer { free(pointer) }
            return String(cString: pointer)
        })
        for _ in 0..<200 where Self.kernelPath(of: pid) != realPath {
            usleep(10_000)
        }
        #expect(Self.kernelPath(of: pid) == realPath)
        let before = ProcessImage.executableUUID(of: pid)
        try FileManager.default.removeItem(at: copy)
        #expect(Self.kernelPath(of: pid) == nil)
        let uuid = try #require(before)
        #expect(ProcessImage.current(pid: pid, path: Self.kernelPath(of: pid)) == .executableUUID(uuid))
    }
}
