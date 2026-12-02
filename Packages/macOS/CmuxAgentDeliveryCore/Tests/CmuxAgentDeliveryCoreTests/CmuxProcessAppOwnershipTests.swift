import Testing
@testable import CmuxAgentDeliveryCore

struct CmuxProcessAppOwnershipTests {
    let treelab = "sh.treelab.app"

    @Test func processOfAnotherAppIsNotOurs() {
        let environment = ["CMUX_BUNDLE_ID": "com.cmuxterm.app", "CMUX_SURFACE_ID": "6F1D2B7E-0C1A-4C55-9C3E-2B7C1F0A9D11"]
        #expect(CmuxProcessAppOwnership.belongsToAnotherApp(environment: environment, ownBundleIdentifier: treelab))
    }

    @Test func processOfThisAppStaysOurs() {
        let environment = ["CMUX_BUNDLE_ID": " sh.treelab.app ", "CMUX_SURFACE_ID": "6F1D2B7E-0C1A-4C55-9C3E-2B7C1F0A9D11"]
        #expect(!CmuxProcessAppOwnership.belongsToAnotherApp(environment: environment, ownBundleIdentifier: treelab))
    }

    @Test func missingOrBlankMarkerKeepsTheProcess() {
        let environments: [[String: String]] = [[:], ["CMUX_BUNDLE_ID": ""], ["CMUX_BUNDLE_ID": "  "]]
        for environment in environments {
            #expect(!CmuxProcessAppOwnership.belongsToAnotherApp(environment: environment, ownBundleIdentifier: treelab))
        }
    }

    @Test func unknownOwnIdentifierKeepsTheProcess() {
        let environment = ["CMUX_BUNDLE_ID": "com.cmuxterm.app"]
        #expect(!CmuxProcessAppOwnership.belongsToAnotherApp(environment: environment, ownBundleIdentifier: nil))
        #expect(!CmuxProcessAppOwnership.belongsToAnotherApp(environment: environment, ownBundleIdentifier: ""))
    }
}
