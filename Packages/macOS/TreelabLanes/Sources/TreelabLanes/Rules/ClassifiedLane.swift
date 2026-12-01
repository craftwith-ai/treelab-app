/// A lane with its place in the counter.
public struct ClassifiedLane: Sendable, Equatable, Identifiable {
    /// The lane read from lab.
    public var record: LaneRecord
    /// Its place in the counter.
    public var status: LaneStatus

    /// `project/lane`.
    public var id: String { record.id }

    /// Creates a classified lane.
    /// - Parameters:
    ///   - record: the lane.
    ///   - status: its status.
    public init(record: LaneRecord, status: LaneStatus) {
        self.record = record
        self.status = status
    }
}
