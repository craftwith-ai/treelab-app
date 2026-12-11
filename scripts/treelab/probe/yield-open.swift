// Stands in for the private Treelab app's "Open the terminal" and "Open the settings" (engine contract, § 3): launched
// in front by `open`, it yields activation to the engine (macOS 14+ cooperative activation), then sends
// `cmux rpc <method> [params]` (default engine.open_terminal) and writes the CLI's answer to a file.
// As in a real app, its main run loop turns all along: the message waits in the background, and once it yielded the
// front it never asks for it again. (Blocked in applicationDidFinishLaunching, it took the front back from the engine.)
// Usage (inside a .app bundle, through open): yield-open <engine-bundle-id> <cli> <socket> <answer-file> [method [params]]
// The answer file gets the CLI's stdout, then a last line "rc=<n>" (rc=90 when the probe never got the front).
import AppKit

final class Delegate: NSObject, NSApplicationDelegate {
    let arguments: [String]
    private var sent = false
    init(arguments: [String]) { self.arguments = arguments }

    func applicationDidFinishLaunching(_ notification: Notification) {
        // `open` already gives it the front: it asks for it only when that did not happen.
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [self] in if !sent { NSApp.activate() } }
        DispatchQueue.main.asyncAfter(deadline: .now() + 5) { [self] in
            if !sent { Self.finish("rc=90\n", to: arguments[4]) }
        }
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        guard !sent else { return }
        sent = true
        NSApp.yieldActivation(toApplicationWithBundleIdentifier: arguments[1])
        let arguments = arguments
        DispatchQueue.global(qos: .userInitiated).async { Self.send(arguments) }
    }

    private static func send(_ arguments: [String]) {
        let (cli, socket, answerFile) = (arguments[2], arguments[3], arguments[4])
        let process = Process()
        process.executableURL = URL(fileURLWithPath: cli)
        process.arguments = ["rpc"] + (arguments.count > 5 ? Array(arguments[5...]) : ["engine.open_terminal"])
        process.environment = [
            "HOME": NSHomeDirectory(), "PATH": "/usr/bin:/bin", "CMUX_SOCKET_PATH": socket,
        ]
        let output = Pipe()
        process.standardOutput = output
        do { try process.run() } catch { finish("rc=91\n", to: answerFile) }
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        finish(String(decoding: data, as: UTF8.self) + "rc=\(process.terminationStatus)\n", to: answerFile)
    }

    private static func finish(_ text: String, to path: String) -> Never {
        try? text.write(toFile: path, atomically: true, encoding: .utf8)
        exit(0)
    }
}

let arguments = CommandLine.arguments
guard (5...7).contains(arguments.count) else {
    FileHandle.standardError.write(Data("usage: yield-open <engine-bundle-id> <cli> <socket> <answer-file> [method [params]]\n".utf8))
    exit(2)
}
let app = NSApplication.shared
app.setActivationPolicy(.regular)
let delegate = Delegate(arguments: arguments)
app.delegate = delegate
app.run()
