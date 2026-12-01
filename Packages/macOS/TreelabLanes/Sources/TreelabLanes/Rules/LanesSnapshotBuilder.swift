/// Builds a ``LanesSnapshot`` from projects and lanes: classification and each project's indicators.
public struct LanesSnapshotBuilder: Sendable {
    private let rule: LaneStatusRule

    /// Creates a builder.
    /// - Parameter rule: the status rule, the accepted one by default.
    public init(rule: LaneStatusRule = LaneStatusRule()) {
        self.rule = rule
    }

    /// Builds the snapshot.
    /// - Parameters:
    ///   - projects: projects read from lab; a lane whose project is missing gets a project without a root.
    ///   - lanes: lanes read from lab.
    ///   - labVersion: lab's version.
    /// - Returns: projects by name, each with its lanes and indicators.
    public func snapshot(projects: [ProjectRecord], lanes: [LaneRecord], labVersion: String?) -> LanesSnapshot {
        var byProject: [String: ProjectRecord] = [:]
        for project in projects { byProject[project.project] = project }
        for lane in lanes where byProject[lane.project] == nil {
            byProject[lane.project] = ProjectRecord(project: lane.project, root: "")
        }
        let classified = lanes.map { ClassifiedLane(record: $0, status: rule.status(of: $0)) }
        let grouped = Dictionary(grouping: classified, by: \.record.project)
        let entries = byProject.values
            .sorted { $0.project.localizedStandardCompare($1.project) == .orderedAscending }
            .map { project -> ProjectLanes in
                let lanes = (grouped[project.project] ?? [])
                    .sorted { $0.record.lane.localizedStandardCompare($1.record.lane) == .orderedAscending }
                var counts = StatusCounts()
                for lane in lanes { counts.add(lane.status) }
                return ProjectLanes(project: project, lanes: lanes, counts: counts)
            }
        return LanesSnapshot(projects: entries, labVersion: labVersion)
    }
}
