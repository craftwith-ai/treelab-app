public import Foundation

/// A stand-in for lab that never runs a program: it accepts the reader declaration, answers
/// `lab ginkgo status` from the demo folder's `ginkgo-status` (read through ``SnapshotFileGate``), and
/// refuses every action. Used to show invented lanes (screens, trials) without touching the user's lab.
public struct DemoLabRunner: LabCommandRunning {
    private let folder: URL
    private let gate: SnapshotFileGate

    /// Creates the stand-in.
    /// - Parameters:
    ///   - folder: the demo folder.
    ///   - gate: the file checks.
    public init(folder: URL, gate: SnapshotFileGate = SnapshotFileGate()) {
        self.folder = folder
        self.gate = gate
    }

    /// Answers without running anything.
    /// - Parameter command: the command.
    /// - Returns: an empty success for the reader declaration, Ginkgo's status file, a refusal otherwise.
    public func run(_ command: LabCommand) async throws -> LabCommandOutput {
        switch command {
        case .snapshot:
            return LabCommandOutput(status: 0, standardOutput: "", standardError: "")
        case .ginkgoStatus:
            // `ginkgo-status` of the demo folder; none: an old Ginkgo, so nothing is ever launched.
            let text = (try? gate.read(folder.appendingPathComponent("ginkgo-status"), within: folder)) ?? "APP=absent\nKEY=present\n"
            return LabCommandOutput(status: 0, standardOutput: text, standardError: "")
        default:
            return LabCommandOutput(status: 1, standardOutput: "", standardError: "lab: ERROR demo: nothing is sent\n")
        }
    }
}
