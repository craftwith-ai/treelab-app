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

    @Test(arguments: local) func localMethodsStay(_ method: String) {
        #expect(TreelabServiceMethodPolicy(branding: .treelab).allows(method: method))
    }
}
