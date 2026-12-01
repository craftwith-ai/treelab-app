/// Everything the window shows, computed from what lab wrote.
public struct LanesSnapshot: Sendable, Equatable {
    /// Projects by name, each with its lanes and indicators.
    public var projects: [ProjectLanes]
    /// The lab version that wrote the files.
    public var labVersion: String?

    /// An empty snapshot (nothing read yet).
    public static let empty = LanesSnapshot(projects: [], labVersion: nil)

    /// Creates a snapshot.
    /// - Parameters:
    ///   - projects: projects with their lanes.
    ///   - labVersion: lab's version.
    public init(projects: [ProjectLanes], labVersion: String?) {
        self.projects = projects
        self.labVersion = labVersion
    }
}
