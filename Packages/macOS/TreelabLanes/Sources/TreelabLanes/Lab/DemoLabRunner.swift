/// A stand-in for lab that never runs a program: it accepts the reader declaration and does
/// nothing else. Used to show invented lanes (screens) without touching the user's lab.
public struct DemoLabRunner: LabCommandRunning {
    /// Creates the stand-in.
    public init() {}

    /// Answers without running anything.
    /// - Parameter command: the command.
    /// - Returns: an empty success for the reader declaration.
    public func run(_ command: LabCommand) async throws -> LabCommandOutput {
        switch command {
        case .snapshot:
            return LabCommandOutput(status: 0, standardOutput: "", standardError: "")
        }
    }
}
