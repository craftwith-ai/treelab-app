// Reads how a running app shows itself, without touching it: Dock presence (activation policy),
// hidden, frontmost, its on-screen windows and its menu bar (status item) windows.
// Usage: app-presence <bundle-id>
// Prints one line per running instance: pid=<n> policy=<regular|accessory|prohibited> hidden=<0|1>
// active=<0|1> windows=<n> statusitems=<n>, or "running=0". Window owner, layer and bounds need no
// screen recording permission.
import AppKit
import CoreGraphics

let arguments = CommandLine.arguments
guard arguments.count == 2 else {
    FileHandle.standardError.write(Data("usage: app-presence <bundle-id>\n".utf8))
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
