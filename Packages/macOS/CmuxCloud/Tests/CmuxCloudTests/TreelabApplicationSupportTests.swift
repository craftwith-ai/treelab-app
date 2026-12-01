@testable import CmuxCloud
import CmuxFoundation
import Foundation
import Testing

/// Treelab keeps its phone-push queue and its mobile device identity to itself: its files live
/// in its own Application Support folder and it never adopts the device ID of the user's cmux
/// (lane dossier-cmuxterm, lot 03).
@Suite struct TreelabApplicationSupportTests {
    private let support = URL(fileURLWithPath: "/tmp/treelab-app-support", isDirectory: true)

    @Test func phonePushQueueFollowsTheBrand() {
        #expect(
            PhonePushQueueStore.liveFileURL(applicationSupport: support, branding: .treelab).path
                == "/tmp/treelab-app-support/sh.treelab.app/phone-push-queue-v1.json"
        )
        #expect(
            PhonePushQueueStore.liveFileURL(applicationSupport: support, branding: .cmux).path
                == "/tmp/treelab-app-support/cmux/phone-push-queue-v1.json"
        )
    }

    @Test func sharedDeviceIDFileFollowsTheBrand() {
        #expect(
            MobileHostIdentity.sharedDeviceIDURL(applicationSupport: support, branding: .treelab).path
                == "/tmp/treelab-app-support/sh.treelab.app/mobile-host-device-id"
        )
        #expect(
            MobileHostIdentity.sharedDeviceIDURL(applicationSupport: support, branding: .cmux).path
                == "/tmp/treelab-app-support/cmux/mobile-host-device-id"
        )
    }

    @Test func treelabNeverReadsTheCmuxDeviceIDDefaults() {
        #expect(MobileHostIdentity.stableDefaultsSuiteName(mainBundleIdentifier: "sh.treelab.app", branding: .treelab) == nil)
        // Upstream: a cmux debug build reads the Release build's defaults; the Release build reads its own.
        #expect(
            MobileHostIdentity.stableDefaultsSuiteName(mainBundleIdentifier: "com.cmuxterm.app.debug", branding: .cmux)
                == "com.cmuxterm.app"
        )
        #expect(MobileHostIdentity.stableDefaultsSuiteName(mainBundleIdentifier: "com.cmuxterm.app", branding: .cmux) == nil)
    }
}
