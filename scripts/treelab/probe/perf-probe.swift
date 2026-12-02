// Times what a person waits for in a running Treelab engine, on the clock the kernel counts from boot
// (CLOCK_UPTIME_RAW, the same as Python's time.CLOCK_UPTIME_RAW and as ScreenCaptureKit's frame display times).
// Built and run by scripts/treelab/engine-perf.py; never launches anything but the app path it is given.
// `launch` and `keys` refuse (rc 2, before doing anything) an app or a process whose bundle id is not sh.treelab.app.
//
// Usage: perf-probe stamp <file>
//          Writes the clock in nanoseconds to <file> (through <file>.part, renamed): the first command of a new
//          terminal uses it to say when it ran.
//        perf-probe launch <app> <state dir> <timeout ms>
//          Runs `open --env CMUX_SOCKET_MODE=automation -g <app>` with this process's environment and polls every
//          2 ms for the app's main process, its first on-screen window (owner, layer 0, wider than 100 points: no
//          screen recording needed) and the socket named in <state dir>/last-socket-path answering ping.
//          Prints PID=, WINDOW_MS=, SOCKET_MS= (from just before `open`), SOCKET_KIND=pong|connect; rc 1 on timeout.
//        perf-probe keys <pid> <count>
//          Captures the pid's largest on-screen window with ScreenCaptureKit, then posts <count> spaces to the pid
//          (the same character on every keyboard layout), 120 to 200 ms apart; the caller stops the terminal's
//          program with text. Prints "post<TAB>i<TAB>ns" before each key, and "frame<TAB>i<TAB>ns"
//          with the display time of the first captured frame that differs from the one shown before that key
//          (nothing for a key whose answer never showed within 500 ms). Needs the screen capture and accessibility
//          permissions of the terminal that runs it.
import AppKit
import CoreGraphics
import CoreMedia
import CoreVideo
import Darwin
import Foundation
import ScreenCaptureKit

func uptimeNs() -> UInt64 { clock_gettime_nsec_np(CLOCK_UPTIME_RAW) }

var timebase = mach_timebase_info_data_t()
mach_timebase_info(&timebase)
func machToNs(_ ticks: UInt64) -> UInt64 { ticks * UInt64(timebase.numer) / UInt64(timebase.denom) }

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data("perf-probe: \(message)\n".utf8))
    exit(1)
}

func ms(_ from: UInt64, _ to: UInt64) -> String { String(format: "%.3f", Double(to &- from) / 1e6) }

let treelabBundleID = "sh.treelab.app"

func refuse(_ message: String) -> Never {
    FileHandle.standardError.write(Data("REFUSED: \(message)\n".utf8))
    exit(2)
}

func requireTreelab(app: String) {
    let found = Bundle(path: app)?.bundleIdentifier
    guard found == treelabBundleID else { refuse("\(app) is not a Treelab (bundle id \(found ?? "none"))") }
}

func requireTreelab(pid: pid_t) {
    let found = NSRunningApplication(processIdentifier: pid)?.bundleIdentifier
    guard found == treelabBundleID else { refuse("pid \(pid) is not a Treelab (bundle id \(found ?? "none"))") }
}

// MARK: stamp

func stamp(_ path: String) {
    let now = uptimeNs()
    do {
        try "\(now)\n".write(toFile: path + ".part", atomically: false, encoding: .utf8)
        try FileManager.default.moveItem(atPath: path + ".part", toPath: path)
    } catch {
        fail("stamp: \(error)")
    }
}

// MARK: launch

func enginePid(appPath: String) -> pid_t? {
    let capacity = Int(proc_listallpids(nil, 0)) + 64
    var pids = [pid_t](repeating: 0, count: capacity)
    let count = Int(proc_listallpids(&pids, Int32(capacity * MemoryLayout<pid_t>.size)))
    let prefix = appPath + "/Contents/MacOS/"
    var buffer = [CChar](repeating: 0, count: 4096)
    for pid in pids.prefix(max(0, count)) where pid > 0 {
        guard proc_pidpath(pid, &buffer, UInt32(buffer.count)) > 0 else { continue }
        let path = String(cString: buffer)
        if path.hasPrefix(prefix), !path.dropFirst(prefix.count).contains("/") { return pid }
    }
    return nil
}

func hasWindow(pid: pid_t) -> Bool {
    let options: CGWindowListOption = [.optionOnScreenOnly, .excludeDesktopElements]
    guard let list = CGWindowListCopyWindowInfo(options, kCGNullWindowID) as? [[String: Any]] else { return false }
    return list.contains { info in
        let owner = (info[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value
        let layer = (info[kCGWindowLayer as String] as? NSNumber)?.intValue
        let bounds = info[kCGWindowBounds as String] as? [String: Any]
        let width = (bounds?["Width"] as? NSNumber)?.doubleValue ?? 0
        return owner == pid && layer == 0 && width > 100
    }
}

/// 2 = answered PONG, 1 = accepted a connection only, 0 = no listener.
func ping(_ path: String) -> Int {
    let fd = socket(AF_UNIX, SOCK_STREAM, 0)
    guard fd >= 0 else { return 0 }
    defer { close(fd) }
    var address = sockaddr_un()
    address.sun_family = sa_family_t(AF_UNIX)
    let bytes = Array(path.utf8) + [0]
    guard bytes.count <= MemoryLayout.size(ofValue: address.sun_path) else { return 0 }
    withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: bytes) }
    let connected = withUnsafePointer(to: &address) {
        $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
            connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
        }
    }
    guard connected == 0 else { return 0 }
    var timeout = timeval(tv_sec: 0, tv_usec: 300_000)
    setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
    let message = Array("ping\n".utf8)
    _ = message.withUnsafeBytes { write(fd, $0.baseAddress, $0.count) }
    var reply = [UInt8](repeating: 0, count: 128)
    let read = Darwin.read(fd, &reply, reply.count)
    return read > 0 && String(decoding: reply[0..<read], as: UTF8.self).contains("PONG") ? 2 : 1
}

func socketPath(stateDir: String) -> String {
    let file = (stateDir as NSString).appendingPathComponent("last-socket-path")
    if let text = try? String(contentsOfFile: file, encoding: .utf8),
       let first = text.split(separator: "\n").first, !first.isEmpty {
        return String(first)
    }
    return (stateDir as NSString).appendingPathComponent("treelab.sock")
}

func launch(app: String, stateDir: String, timeoutMs: UInt64) {
    requireTreelab(app: app)
    let opener = Process()
    opener.executableURL = URL(fileURLWithPath: "/usr/bin/open")
    opener.arguments = ["--env", "CMUX_SOCKET_MODE=automation", "-g", app]
    let started = uptimeNs()
    do { try opener.run() } catch { fail("open: \(error)") }
    let deadline = started + timeoutMs * 1_000_000
    var pid: pid_t?
    var windowAt: UInt64?
    var socketAt: UInt64?
    var connectAt: UInt64?
    var lastPing: UInt64 = 0
    while uptimeNs() < deadline, windowAt == nil || socketAt == nil {
        if pid == nil { pid = enginePid(appPath: app) }
        if let pid, windowAt == nil, hasWindow(pid: pid) { windowAt = uptimeNs() }
        if pid != nil, socketAt == nil, uptimeNs() - lastPing > 5_000_000 {
            lastPing = uptimeNs()
            switch ping(socketPath(stateDir: stateDir)) {
            case 2: socketAt = uptimeNs()
            case 1: if connectAt == nil { connectAt = uptimeNs() }
            default: break
            }
        }
        usleep(2_000)
    }
    guard let pid, let windowAt else { fail("no engine window within \(timeoutMs) ms") }
    let socketReady = socketAt ?? connectAt
    guard let socketReady else { fail("the socket never accepted a connection within \(timeoutMs) ms") }
    print("PID=\(pid)")
    print("WINDOW_MS=\(ms(started, windowAt))")
    print("SOCKET_MS=\(ms(started, socketReady))")
    print("SOCKET_KIND=\(socketAt != nil ? "pong" : "connect")")
}

// MARK: keys

final class FrameWatcher: NSObject, SCStreamOutput, @unchecked Sendable {
    private let lock = NSLock()
    private var signature: UInt64 = 0
    private var shownAt: UInt64 = 0

    func stream(_ stream: SCStream, didOutputSampleBuffer sample: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen,
              let attachments = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false)
                as? [[SCStreamFrameInfo: Any]],
              let info = attachments.first,
              let rawStatus = info[.status] as? Int,
              SCFrameStatus(rawValue: rawStatus) == .complete,
              let pixels = CMSampleBufferGetImageBuffer(sample) else { return }
        let displayed = (info[.displayTime] as? UInt64).map(machToNs) ?? uptimeNs()
        CVPixelBufferLockBaseAddress(pixels, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pixels, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(pixels) else { return }
        let width = CVPixelBufferGetWidth(pixels)
        let height = CVPixelBufferGetHeight(pixels)
        let rowBytes = CVPixelBufferGetBytesPerRow(pixels)
        let bytes = base.assumingMemoryBound(to: UInt8.self)
        var sum: UInt64 = 0
        for y in stride(from: 0, to: height, by: 4) {
            for x in stride(from: 0, to: width, by: 4) {
                let offset = y * rowBytes + x * 4
                sum &+= UInt64(bytes[offset]) &+ (UInt64(bytes[offset + 1]) << 8) &+ (UInt64(bytes[offset + 2]) << 16)
            }
        }
        lock.lock()
        signature = sum
        shownAt = displayed
        lock.unlock()
    }

    func latest() -> (signature: UInt64, shownAt: UInt64) {
        lock.lock()
        defer { lock.unlock() }
        return (signature, shownAt)
    }
}

func post(_ key: CGKeyCode, to pid: pid_t, source: CGEventSource?) {
    CGEvent(keyboardEventSource: source, virtualKey: key, keyDown: true)?.postToPid(pid)
    CGEvent(keyboardEventSource: source, virtualKey: key, keyDown: false)?.postToPid(pid)
}

/// Space: the same character whatever the keyboard layout (the key code of "a" types "q" on AZERTY).
let measuredKey: CGKeyCode = 49

func keys(pid: pid_t, count: Int) async throws {
    requireTreelab(pid: pid)
    // A command-line tool has no window-server connection yet: without this call, creating the capture stream
    // aborts the probe (assertion CGS_REQUIRE_INIT).
    _ = CGMainDisplayID()
    let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
    let windows = content.windows.filter {
        $0.owningApplication?.processID == pid && $0.windowLayer == 0 && $0.frame.width > 100
    }
    guard let window = windows.max(by: { $0.frame.width * $0.frame.height < $1.frame.width * $1.frame.height }) else {
        fail("no on-screen window for pid \(pid)")
    }
    let configuration = SCStreamConfiguration()
    configuration.width = max(64, Int(window.frame.width / 2))
    configuration.height = max(64, Int(window.frame.height / 2))
    configuration.minimumFrameInterval = CMTime(value: 1, timescale: 240)
    configuration.queueDepth = 6
    configuration.pixelFormat = kCVPixelFormatType_32BGRA
    configuration.showsCursor = false
    let watcher = FrameWatcher()
    let stream = SCStream(filter: SCContentFilter(desktopIndependentWindow: window), configuration: configuration,
                          delegate: nil)
    try stream.addStreamOutput(watcher, type: .screen, sampleHandlerQueue: DispatchQueue(label: "perf-probe.frames"))
    try await stream.startCapture()
    try await Task.sleep(nanoseconds: 1_000_000_000)
    let source = CGEventSource(stateID: .hidSystemState)
    for index in 0..<count {
        try await Task.sleep(nanoseconds: UInt64.random(in: 120_000_000...200_000_000))
        let before = watcher.latest().signature
        let postedAt = uptimeNs()
        post(measuredKey, to: pid, source: source)
        print("post\t\(index)\t\(postedAt)")
        while uptimeNs() < postedAt + 500_000_000 {
            let frame = watcher.latest()
            if frame.signature != before, frame.shownAt >= postedAt {
                print("frame\t\(index)\t\(frame.shownAt)")
                break
            }
            try await Task.sleep(nanoseconds: 500_000)
        }
    }
    try await stream.stopCapture()
}

// MARK: main

let arguments = CommandLine.arguments
switch arguments.count > 1 ? arguments[1] : "" {
case "stamp" where arguments.count == 3:
    stamp(arguments[2])
case "launch" where arguments.count == 5:
    guard let timeout = UInt64(arguments[4]) else { fail("timeout must be milliseconds") }
    launch(app: arguments[2], stateDir: arguments[3], timeoutMs: timeout)
case "keys" where arguments.count == 4:
    guard let pid = pid_t(arguments[2]), let count = Int(arguments[3]) else { fail("keys <pid> <count>") }
    do { try await keys(pid: pid, count: count) } catch { fail("keys: \(error)") }
default:
    FileHandle.standardError.write(Data("usage: perf-probe stamp <file> | launch <app> <state dir> <timeout ms> | keys <pid> <count>\n".utf8))
    exit(2)
}
exit(0)
