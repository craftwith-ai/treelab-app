import CmuxControlSocket
import CmuxFoundation
import Testing

/// Treelab's socket refuses every method that leads to a Manaflow service; cmux answers them all.
@Suite("Treelab service methods")
struct TreelabServiceMethodPolicyTests {
    private static let services = [
        "auth.status", "auth.sign_in_url", "auth.begin_sign_in", "auth.sign_out", "auth.team.list",
        "auth.team.accept_invite", "auth.future_method", "billing.checkout", "vm.billing_checkout",
        "coderouter.handoff.begin", "coderouter.handoff.arm", "coderouter.handoff.complete",
        "coderouter.machines", "coderouter.claude_upstream.set", "feedback.open", "feedback.submit",
    ]
    private static let local = [
        "auth.login", "system.ping", "system.capabilities", "feed.push", "vm.list",
        "workspace.list", "authx.status", "",
    ]

    @Test(arguments: services) func treelabRefusesManaflowServices(_ method: String) {
        #expect(!TreelabServiceMethodPolicy(branding: .treelab).allows(method: method))
        #expect(TreelabServiceMethodPolicy(branding: .cmux).allows(method: method))
    }

    /// The handoff is refused before the dispatchers: its refusal keeps the request's id, or the
    /// client reports a mismatched response instead of the reason.
    @Test(arguments: ["begin", "arm", "complete"]) func aRefusedHandoffKeepsItsRequest(_ step: String) {
        let line = #"{"id":"r-1","method":"coderouter.handoff.\#(step)","params":{}}"#
        let refused = TreelabServiceMethodPolicy(branding: .treelab).refusedHandoff(line: line)
        #expect(refused?.id == .string("r-1"))
        #expect(refused?.method == "coderouter.handoff.\(step)")
        #expect(TreelabServiceMethodPolicy(branding: .cmux).refusedHandoff(line: line) == nil)
        let other = #"{"id":"r-1","method":"system.ping","params":{}}"#
        #expect(TreelabServiceMethodPolicy(branding: .treelab).refusedHandoff(line: other) == nil)
    }

    @Test(arguments: local) func localMethodsStay(_ method: String) {
        #expect(TreelabServiceMethodPolicy(branding: .treelab).allows(method: method))
    }
}
