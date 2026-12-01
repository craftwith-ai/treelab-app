/// A lab command Treelab runs, as a list of arguments (never a shell line).
///
/// Every value is one argument: text typed by the user or written by a lane is never split,
/// expanded or interpreted.
public enum LabCommand: Sendable, Equatable {
    /// Declares Treelab as the reader of the snapshot and rewrites it (`lab app snapshot --reader <pid>`),
    /// for every project or for one lane.
    case snapshot(readerPID: Int32, project: LabName?, lane: LabName?)

    /// The arguments passed to lab, program name excluded.
    public var arguments: [String] {
        switch self {
        case let .snapshot(pid, project, lane):
            var arguments = ["app", "snapshot", "--reader", String(pid)]
            if let project {
                arguments.append(project.value)
                if let lane { arguments.append(lane.value) }
            }
            return arguments
        }
    }
}
