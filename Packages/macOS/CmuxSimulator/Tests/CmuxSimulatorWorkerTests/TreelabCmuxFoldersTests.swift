import CmuxFoundation
import Foundation
import Testing

@testable import CmuxSimulatorWorker

/// Treelab compiles its simulator helpers into its own cache folders, never into those of the
/// user's cmux (lane dossier-cmuxterm, lot 04).
@Suite struct TreelabCmuxFoldersTests {
    private let caches = URL(fileURLWithPath: "/tmp/treelab-caches", isDirectory: true)

    @Test func cameraInjectorCacheFollowsTheBrand() {
        #expect(
            SimulatorCameraInjectorCompiler.cacheRoot(caches: caches, cacheKey: "k1", branding: .treelab).path
                == "/tmp/treelab-caches/sh.treelab.app/SimulatorCameraInjector/k1"
        )
        #expect(
            SimulatorCameraInjectorCompiler.cacheRoot(caches: caches, cacheKey: "k1", branding: .cmux).path
                == "/tmp/treelab-caches/cmux/SimulatorCameraInjector/k1"
        )
    }

    @Test @MainActor func accessibilityToolsCacheFollowsTheBrand() {
        #expect(
            SimulatorAXSettingsAdapter.defaultCacheDirectory(caches: caches, branding: .treelab).path
                == "/tmp/treelab-caches/sh.treelab.simulator-tools"
        )
        #expect(
            SimulatorAXSettingsAdapter.defaultCacheDirectory(caches: caches, branding: .cmux).path
                == "/tmp/treelab-caches/com.cmuxterm.simulator-tools"
        )
    }
}
