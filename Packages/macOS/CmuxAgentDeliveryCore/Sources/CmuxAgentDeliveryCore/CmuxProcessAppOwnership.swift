import Foundation

/// Tells whether a process found on the Mac was started by this app or by another cmux-based app.
///
/// Every cmux-based app marks the processes of its terminals with `CMUX_BUNDLE_ID`. A process
/// marked with another app's identifier belongs to that app: its scope names that app's
/// workspaces, so this app neither attributes it nor reads its arguments for agent rules.
public enum CmuxProcessAppOwnership {
    /// The environment variable that names the app owning a terminal's processes.
    public static let bundleIdentifierKey = "CMUX_BUNDLE_ID"

    /// True only when the process names another app; an absent or blank marker, or an unknown
    /// own identifier, keeps the process (older shells and tests carry no marker).
    public static func belongsToAnotherApp(environment: [String: String], ownBundleIdentifier: String?) -> Bool {
        guard let own = ownBundleIdentifier?.trimmingCharacters(in: .whitespacesAndNewlines), !own.isEmpty,
              let marker = environment[bundleIdentifierKey]?.trimmingCharacters(in: .whitespacesAndNewlines),
              !marker.isEmpty else {
            return false
        }
        // Bundle identifiers compare case-insensitively on macOS; a doubtful match keeps the process.
        return marker.caseInsensitiveCompare(own) != .orderedSame
    }
}
