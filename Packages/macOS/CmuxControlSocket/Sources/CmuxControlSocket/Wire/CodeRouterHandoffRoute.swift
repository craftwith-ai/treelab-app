/// Stub (red step): recognizes nothing.
public enum CodeRouterHandoffRoute: Sendable, Equatable {
    case complete, begin, arm
    public init?(line: String) { return nil }
}
