/// Stub: owns every process (red step).
public enum CmuxProcessAppOwnership {
    public static func belongsToAnotherApp(environment: [String: String], ownBundleIdentifier: String?) -> Bool {
        false
    }
}
