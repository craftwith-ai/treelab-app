// Reads how a running app shows itself, without touching it: Dock presence (activation policy),
// hidden, frontmost, its on-screen windows and its menu bar (status item) windows.
// Usage: app-presence <bundle-id>
// Prints one line per running instance: pid=<n> policy=<regular|accessory|prohibited> hidden=<0|1>
// active=<0|1> windows=<n> statusitems=<n>, or "running=0". Window owner, layer and bounds need no
// screen recording permission.
// Usage: app-presence --watch <seconds> <bundle-id>
// Samples the app's activation policy every 10 ms for that long, the app launched or not yet, and prints
// "samples=<n> running=<n> regular=<n> first_regular_ms=<ms|-> last_regular_ms=<ms|->": a Dock icon shown even for
// a moment during a launch counts (regular > 0).
import AppKit
import CoreGraphics

let arguments = CommandLine.arguments
if arguments.count == 4, arguments[1] == "--watch", let seconds = Double(arguments[2]) {
    let start = Date()
    var samples = 0, running = 0, regular = 0
    var firstRegular: Int?, lastRegular: Int?
    while Date().timeIntervalSince(start) < seconds {
        // The run loop turn refreshes the running-application objects' policy.
        RunLoop.current.run(until: Date().addingTimeInterval(0.01))
        let apps = NSRunningApplication.runningApplications(withBundleIdentifier: arguments[3])
        samples += 1
        if !apps.isEmpty { running += 1 }
        if apps.contains(where: { $0.activationPolicy == .regular }) {
            let ms = Int(Date().timeIntervalSince(start) * 1000)
            regular += 1
            firstRegular = firstRegular ?? ms
            lastRegular = ms
        }
    }
    print("samples=\(samples) running=\(running) regular=\(regular) first_regular_ms=\(firstRegular.map(String.init) ?? "-") last_regular_ms=\(lastRegular.map(String.init) ?? "-")")
    exit(0)
}
guard arguments.count == 2 else {
    FileHandle.standardError.write(Data("usage: app-presence <bundle-id> | app-presence --watch <seconds> <bundle-id>\n".utf8))
    exit(2)
}
let apps = NSRunningApplication.runningApplications(withBundleIdentifier: arguments[1])
if apps.isEmpty {
    print("running=0")
    exit(0)
}
let infos = (CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]]) ?? []
for app in apps {
    let pid = app.processIdentifier
    let owned = infos.filter { ($0[kCGWindowOwnerPID as String] as? Int32) == pid }
    func size(_ info: [String: Any]) -> CGSize {
        let bounds = info[kCGWindowBounds as String] as? [String: Any] ?? [:]
        return CGSize(width: bounds["Width"] as? Double ?? 0, height: bounds["Height"] as? Double ?? 0)
    }
    let windows = owned.filter { ($0[kCGWindowLayer as String] as? Int) == 0 && size($0).width >= 200 && size($0).height >= 150 }
    let statusLevel = Int(CGWindowLevelForKey(.statusWindow))
    let statusItems = owned.filter { ($0[kCGWindowLayer as String] as? Int) == statusLevel }
    let policy: String
    switch app.activationPolicy {
    case .regular: policy = "regular"
    case .accessory: policy = "accessory"
    case .prohibited: policy = "prohibited"
    @unknown default: policy = "unknown"
    }
    print("pid=\(pid) policy=\(policy) hidden=\(app.isHidden ? 1 : 0) active=\(app.isActive ? 1 : 0) windows=\(windows.count) statusitems=\(statusItems.count)")
}
