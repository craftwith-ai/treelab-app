import Foundation
import Testing
@testable import CmuxControlSocket

/// One classification of a socket line, read by every gate that asks whether it is a CodeRouter
/// handoff step: the same parser and unwrapping as the three method checks it replaces.
@Suite("CodeRouterHandoffRoute")
struct CodeRouterHandoffRouteTests {
    /// The rule the socket gates applied, one full parse per question asked.
    private func legacyMethod(_ line: String) -> String? {
        let unwrapped = SocketClientCapabilityCommand(line)?.command ?? line
        return ControlRequestParser().lenientRequest(fromLine: unwrapped)?.method
    }

    private func expected(_ line: String) -> CodeRouterHandoffRoute? {
        switch legacyMethod(line) {
        case "coderouter.handoff.complete": .complete
        case "coderouter.handoff.begin": .begin
        case "coderouter.handoff.arm": .arm
        default: nil
        }
    }

    static let lines: [String] = [
        #"{"id":"1","method":"coderouter.handoff.complete","params":{}}"#,
        #"{"id":"2","method":"coderouter.handoff.begin","params":{"protocolVersion":2}}"#,
        #"{"id":"3","method":"coderouter.handoff.arm","params":{}}"#,
        // The parser trims the method: a padded method is still the handoff step.
        #"{"id":"4","method":" coderouter.handoff.complete ","params":{}}"#,
        // JSON escapes decode to the same method (`\u002e` is a dot, `\u0062` a "b").
        #"{"id":"5","method":"coderouter\u002ehandoff\u002e\u0062egin","params":{}}"#,
        // Surrounding whitespace on the line: the lenient parse trims it too.
        "  " + #"{"id":"6","method":"coderouter.handoff.arm","params":{}}"# + " ",
        // Capability envelope: the inner command is classified.
        "_cmux_capability_v1 opaque-capability " + #"{"id":"7","method":"coderouter.handoff.begin","params":{}}"#,
        #"{"id":"8","method":"agent.message.poll","params":{"surface_id":"A","register":false}}"#,
        #"{"id":"9","method":"coderouter.handoff.completed","params":{}}"#,
        #"{"id":"10","method":"coderouter.handoff","params":{}}"#,
        "ping",
        "{",
        #"{"id":"11","params":{}}"#,
        "",
    ]

    @Test(arguments: lines)
    func classifiesAsTheThreeMethodChecksDid(_ line: String) {
        #expect(CodeRouterHandoffRoute(line: line) == expected(line))
    }

    @Test func eachStepIsRecognized() {
        #expect(CodeRouterHandoffRoute(line: Self.lines[0]) == .complete)
        #expect(CodeRouterHandoffRoute(line: Self.lines[1]) == .begin)
        #expect(CodeRouterHandoffRoute(line: Self.lines[2]) == .arm)
        #expect(CodeRouterHandoffRoute(line: Self.lines[3]) == .complete)
        #expect(Self.lines[4].contains(#"\u002e"#))
        #expect(CodeRouterHandoffRoute(line: Self.lines[4]) == .begin)
        #expect(CodeRouterHandoffRoute(line: Self.lines[6]) == .begin)
        #expect(CodeRouterHandoffRoute(line: Self.lines[7]) == nil)
    }
}
