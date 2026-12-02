/// Which CodeRouter handoff step a control-socket line asks for, if any.
///
/// The socket gates ask this of every line several times (exact-frame check, peer re-check,
/// authorization, dispatch); each question used to decode the whole JSON line again. One
/// classification answers them all, with the same rule: the capability envelope unwrapped, then
/// the lenient parse (line and method trimmed, aliased selectors refused), then the method compared.
public enum CodeRouterHandoffRoute: Sendable, Equatable {
    /// `coderouter.handoff.complete`
    case complete
    /// `coderouter.handoff.begin`
    case begin
    /// `coderouter.handoff.arm`
    case arm

    /// Classifies a raw socket line; `nil` for any other request or a line that is not one.
    public init?(line: String) {
        let unwrapped = SocketClientCapabilityCommand(line)?.command ?? line
        switch ControlRequestParser().lenientRequest(fromLine: unwrapped)?.method {
        case "coderouter.handoff.complete": self = .complete
        case "coderouter.handoff.begin": self = .begin
        case "coderouter.handoff.arm": self = .arm
        default: return nil
        }
    }
}
