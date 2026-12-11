// Stands in for the private Treelab app's "Open the terminal" and "Open the settings" (engine contract, § 3): launched
// in front by `open`, it yields activation to the engine (macOS 14+ cooperative activation), then sends
// `cmux rpc <method> [params]` (default engine.open_terminal) and writes the CLI's answer to a file.
// It acts as a running app whose button is clicked: its main run loop turns all along, and it yields only once macOS has
// finished its launch. AppKit ends a launch by reopening windows, which brings the app forward once more: done after the
// yield (the main thread was blocked until then), that took the front back from the engine it had just yielded it to.
// Usage (inside a .app bundle, through open): yield-open <engine-bundle-id> <cli> <socket> <answer-file> [method [params]]
// The answer file gets the CLI's stdout, then a last line "rc=<n>" (rc=90 when the probe is not in
// front one second after its launch: macOS did not give it the front, or something took it, and the engine is not judged).
import AppKit

final class Delegate: NSObject, NSApplicationDelegate {
    let arguments: [String]
    init(arguments: [String]) { self.arguments = arguments }

    func applicationDidFinishLaunching(_ notification: Notification) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [self] in
            guard NSApp.isActive, NSWorkspace.shared.frontmostApplication?.processIdentifier == getpid() else {
                Self.finish("rc=90\n", to: arguments[4])
            }
            NSApp.yieldActivation(toApplicationWithBundleIdentifier: arguments[1])
            DispatchQueue.global(qos: .userInitiated).async { [arguments] in Self.send(arguments) }
        }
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
// The arguments are not files to open (AppKit would open each one, and come forward for it).
UserDefaults.standard.register(defaults: ["NSTreatUnknownArgumentsAsOpen": false])
let app = NSApplication.shared
app.setActivationPolicy(.regular)
let delegate = Delegate(arguments: arguments)
app.delegate = delegate
app.run()
