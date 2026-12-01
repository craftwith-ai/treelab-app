// Stands in for the private Treelab app's "Open the terminal" and "Open the settings" (engine contract, § 3): launched
// in front by `open`, it yields activation to the engine (macOS 14+ cooperative activation), then sends
// `cmux rpc <method> [params]` (default engine.open_terminal) and writes the CLI's answer to a file.
// Usage (inside a .app bundle, through open): yield-open <engine-bundle-id> <cli> <socket> <answer-file> [method [params]]
// The answer file gets the CLI's stdout, then a last line "rc=<n>" (rc=90 when the probe never got the front).
import AppKit

final class Delegate: NSObject, NSApplicationDelegate {
    let arguments: [String]
    init(arguments: [String]) { self.arguments = arguments }

    func applicationDidFinishLaunching(_ notification: Notification) {
        let (engine, cli, socket, answerFile) = (arguments[1], arguments[2], arguments[3], arguments[4])
        NSApp.activate()
        var waited = 0.0
        while !NSApp.isActive && waited < 5 {
            RunLoop.current.run(until: Date().addingTimeInterval(0.1))
            waited += 0.1
        }
        guard NSApp.isActive else { finish("rc=90\n", to: answerFile) }
        NSApp.yieldActivation(toApplicationWithBundleIdentifier: engine)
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

    private func finish(_ text: String, to path: String) -> Never {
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
