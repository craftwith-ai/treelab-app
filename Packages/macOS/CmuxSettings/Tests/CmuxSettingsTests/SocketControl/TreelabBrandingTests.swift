import CmuxFoundation
import Foundation
import Testing

@testable import CmuxSettings

/// Treelab (`sh.treelab.app`) runs beside the user's cmux, so it must never reach cmux's
/// socket, markers or folders; cmux identifiers keep their upstream values.
@Suite struct TreelabBrandingTests {
    private let home = URL(fileURLWithPath: "/Users/test-user", isDirectory: true)
    private let accountHome = FileManager.default.homeDirectoryForCurrentUser

    private var cmuxStableSocket: String {
        CmuxStateDirectory.url(homeDirectory: accountHome)
            .appendingPathComponent("cmux.sock", isDirectory: false).path
    }

    private func defaultSocket(_ bundleIdentifier: String?) -> String {
        SocketControlSettings.defaultSocketPath(
            bundleIdentifier: bundleIdentifier,
            environment: [:],
            isDebugBuild: false,
            currentUserID: 501,
            probeStableDefaultPathEntry: { _ in .missing }
        )
    }

    // MARK: - Treelab gets its own socket, markers and folders

    @Test func treelabStableSocketLivesInItsOwnStateDirectory() {
        let socket = defaultSocket("sh.treelab.app")

        #expect(socket == accountHome.path + "/.local/state/treelab/treelab.sock")
        #expect(socket != cmuxStableSocket)
        #expect(!socket.contains("/cmux"))
    }

    @Test func treelabMarkerFilesNeverNameCmuxMarkers() {
        let directory = AppBranding.treelab.stateDirectory(homeDirectory: home)
        let paths = SocketPathMarkerFiles.paths(
            bundleIdentifier: "sh.treelab.app",
            environment: [:],
            directory: directory
        )

        #expect(paths == [
            "/Users/test-user/.local/state/treelab/last-socket-path",
            "/tmp/treelab-last-socket-path",
        ])
    }

    @Test func treelabFoldersDifferFromCmuxFolders() {
        let support = URL(fileURLWithPath: "/Users/test-user/Library/Application Support", isDirectory: true)

        #expect(AppBranding.treelab.stateDirectory(homeDirectory: home).path
            == "/Users/test-user/.local/state/treelab")
        #expect(AppBranding.treelab.configDirectory(homeDirectory: home).path
            == "/Users/test-user/.config/treelab")
        #expect(AppBranding.treelab.applicationSupportDirectory(in: support).path
            == "/Users/test-user/Library/Application Support/sh.treelab.app")
        #expect(AppBranding.treelab.stateDirectory(homeDirectory: home)
            != AppBranding.cmux.stateDirectory(homeDirectory: home))
        #expect(AppBranding.treelab.applicationSupportDirectory(in: support)
            != AppBranding.cmux.applicationSupportDirectory(in: support))
    }

    // MARK: - Agent and terminal working files (upstream `~/.cmuxterm`)

    @Test func treelabWorkingFilesLiveInItsStateDirectoryNotInCmuxFolder() {
        let treelab = AppBranding.treelab.userStateDirectory(homeDirectory: home)

        #expect(treelab.path == "/Users/test-user/.local/state/treelab")
        #expect(treelab == AppBranding.treelab.stateDirectory(homeDirectory: home))
        #expect(treelab != AppBranding.cmux.userStateDirectory(homeDirectory: home))
        #expect(!treelab.path.contains("cmux"))
    }

    @Test func cmuxWorkingFilesKeepTheUpstreamFolder() {
        #expect(AppBranding.cmux.userStateDirectory(homeDirectory: home).path == "/Users/test-user/.cmuxterm")
        #expect(AppBranding.cmux.userStateDirectoryDisplayPath == "~/.cmuxterm")
    }

    @Test func treelabShowsItsOwnWorkingFolderInMessages() {
        let upstream = "Automation is unavailable. Check ~/.cmuxterm/automations.json, then reload."

        #expect(AppBranding.treelab.userStateDirectoryDisplayPath == "~/.local/state/treelab")
        #expect(AppBranding.treelab.withOwnFolders(upstream)
            == "Automation is unavailable. Check ~/.local/state/treelab/automations.json, then reload.")
        #expect(AppBranding.cmux.withOwnFolders(upstream) == upstream)
    }

    /// Help, settings, messages and agent prompts keep upstream's folder in their source text and
    /// translations; Treelab shows its own folder, named like the files it really uses (lots 01–04).
    @Test(arguments: [
        ("Check ~/.cmuxterm/automations.json, then reload.",
         "Check ~/.local/state/treelab/automations.json, then reload."),
        ("This re-reads ~/.config/cmux/cmux.json, and refreshes terminals.",
         "This re-reads ~/.config/treelab/cmux.json, and refreshes terminals."),
        ("Custom sidebars are SwiftUI-style files in ~/.config/cmux/sidebars.",
         "Custom sidebars are SwiftUI-style files in ~/.config/treelab/sidebars."),
        ("For a personal default, create or edit `~/.config/cmux/dock.json`.",
         "For a personal default, create or edit `~/.config/treelab/dock.json`."),
        ("cmux events --cursor-file ~/.cache/cmux/events.seq --reconnect",
         "cmux events --cursor-file ~/.cache/treelab/events.seq --reconnect"),
        ("Without this, the CLI defaults to ~/.local/state/cmux/cmux.sock and auto-discovers",
         "Without this, the CLI defaults to ~/.local/state/treelab/treelab.sock and auto-discovers"),
        ("scratch files under ~/.local/state/cmux/agent-artifacts. Provider transcripts",
         "scratch files under ~/.local/state/treelab/agent-artifacts. Provider transcripts"),
        ("Hang reports go to ~/Library/Logs/cmux/hangs.",
         "Hang reports go to ~/Library/Logs/sh.treelab.app/hangs."),
        ("See ~/Library/Logs/cmux-update.log", "See ~/Library/Logs/sh.treelab.app-update.log"),
        ("Cleared ~/Library/Caches/cmux", "Cleared ~/Library/Caches/sh.treelab.app"),
        ("~/Library/Application Support/cmux/session.json",
         "~/Library/Application Support/sh.treelab.app/session.json"),
        ("Bundles stay in ~/.cache/cmux-dogfood-feedback/", "Bundles stay in ~/.cache/treelab-dogfood-feedback/"),
    ])
    func treelabShowsItsOwnFoldersInTexts(upstream: String, treelab: String) {
        #expect(AppBranding.treelab.withOwnFolders(upstream) == treelab)
        #expect(AppBranding.cmux.withOwnFolders(upstream) == upstream)
    }

    @Test func treelabShowsItsFoldersInTranslationsAndLongTexts() {
        let french = "Ajoute les barres latérales de ~/.config/cmux/sidebars ; règles dans ~/.cmuxterm/automations.json."
        #expect(AppBranding.treelab.withOwnFolders(french)
            == "Ajoute les barres latérales de ~/.config/treelab/sidebars ; règles dans ~/.local/state/treelab/automations.json.")

        let help = """
        Open the recipe and copy keys into .cmux/cmux.json or ~/.config/cmux/cmux.json.
          mkdir -p ~/.config/cmux/sidebars
          cat > ~/.config/cmux/sidebars/mine.swift
        """
        #expect(AppBranding.treelab.withOwnFolders(help) == """
        Open the recipe and copy keys into .cmux/cmux.json or ~/.config/treelab/cmux.json.
          mkdir -p ~/.config/treelab/sidebars
          cat > ~/.config/treelab/sidebars/mine.swift
        """)
    }

    /// Only a cmux folder written from `~` changes: project `.cmux/` files, file names, the app's
    /// name and look-alike folders stay as written.
    @Test(arguments: [
        "~/.config/cmuxfoo/cmux.json",
        "~/.cmuxterminal",
        "~/.local/state/cmux_old",
        ".cmux/cmux.json and .cmux/dock.json",
        "Write a setting to cmux.json.",
        "Quit cmux",
        "/Users/me/.config/cmux/cmux.json",
    ])
    func treelabKeepsWhatIsNotACmuxFolder(text: String) {
        #expect(AppBranding.treelab.withOwnFolders(text) == text)
    }

    @Test func treelabNamesItsWorkingFolderForTerminalScripts() {
        #expect(AppBranding.userStateDirectoryEnvironmentKey == "CMUX_USER_STATE_DIR")
        #expect(AppBranding.treelab.userStateDirectoryEnvironment(homeDirectory: home)
            == ["CMUX_USER_STATE_DIR": "/Users/test-user/.local/state/treelab"])
    }

    @Test func treelabIgnoresAnInheritedCmuxSocketOverride() {
        let path = SocketControlSettings.socketPath(
            environment: [
                "CMUX_SOCKET_PATH": cmuxStableSocket,
                "CMUX_BUNDLE_ID": "com.cmuxterm.app",
            ],
            bundleIdentifier: "sh.treelab.app",
            isDebugBuild: false,
            currentUserID: 501,
            probeStableDefaultPathEntry: { _ in .missing }
        )

        #expect(path == accountHome.path + "/.local/state/treelab/treelab.sock")
    }

    // MARK: - Unknown identifiers fail closed

    @Test func unknownIdentifierNeverGetsCmuxStableSocket() {
        for identifier in ["org.example.unknown", "sh.treelab.app.beta", ""] {
            let socket = defaultSocket(identifier)
            #expect(socket != cmuxStableSocket, "identifier \(identifier)")
            #expect(!socket.contains("/cmux"), "identifier \(identifier)")
        }
    }

    @Test func brandResolutionFailsClosedToTreelab() {
        #expect(AppBranding.resolve(bundleIdentifier: "com.cmuxterm.app") == .cmux)
        #expect(AppBranding.resolve(bundleIdentifier: "com.cmuxterm.app.nightly") == .cmux)
        #expect(AppBranding.resolve(bundleIdentifier: "com.cmuxterm.app.debug.my-tag") == .cmux)
        #expect(AppBranding.resolve(bundleIdentifier: "sh.treelab.app") == .treelab)
        #expect(AppBranding.resolve(bundleIdentifier: "org.example.unknown") == .treelab)
        #expect(AppBranding.resolve(bundleIdentifier: nil) == .treelab)
        #expect(AppBranding.resolve(bundleIdentifier: "com.cmuxterm.apple") == .treelab)
    }

    @Test func processBrandIsTreelabForTheAppItsCLIAndAnAnonymousBinary() {
        #expect(AppBranding.processBranding(
            mainBundleIdentifier: "sh.treelab.app",
            enclosingAppBundleIdentifier: "sh.treelab.app"
        ) == .treelab)
        // The bundled CLI: its own identity differs, the enclosing app is Treelab.
        #expect(AppBranding.processBranding(
            mainBundleIdentifier: nil,
            enclosingAppBundleIdentifier: "sh.treelab.app"
        ) == .treelab)
        // A binary copied out of any bundle has no identity: never cmux.
        #expect(AppBranding.processBranding(
            mainBundleIdentifier: nil,
            enclosingAppBundleIdentifier: nil
        ) == .treelab)
        #expect(AppBranding.processBranding(
            mainBundleIdentifier: "com.cmuxterm.app",
            enclosingAppBundleIdentifier: "com.cmuxterm.app"
        ) == .cmux)
        // A test host keeps upstream values.
        #expect(AppBranding.processBranding(
            mainBundleIdentifier: "com.apple.dt.xctest.tool",
            enclosingAppBundleIdentifier: "com.apple.dt.Xcode"
        ) == .cmux)
    }

    // MARK: - cmux keeps its upstream values

    @Test func cmuxIdentifiersKeepUpstreamValues() {
        #expect(AppBranding.current == .cmux)
        #expect(CmuxStateDirectory.url(homeDirectory: home).path == "/Users/test-user/.local/state/cmux")
        #expect(defaultSocket("com.cmuxterm.app") == cmuxStableSocket)
        #expect(defaultSocket("com.cmuxterm.app.nightly") == "/tmp/cmux-nightly.sock")
        #expect(defaultSocket("com.cmuxterm.app.staging.my-tag") == "/tmp/cmux-staging-my-tag.sock")
        #expect(SocketControlSettings.legacyStableDefaultSocketPath == "/tmp/cmux.sock")
        #expect(SocketPathMarkerFiles.paths(
            bundleIdentifier: "com.cmuxterm.app",
            environment: [:],
            directory: CmuxStateDirectory.url(homeDirectory: home)
        ) == [
            "/Users/test-user/.local/state/cmux/last-socket-path",
            "/tmp/cmux-last-socket-path",
        ])
        #expect(SocketControlSettings.userScopedStableSocketPath(currentUserID: 501)
            == CmuxStateDirectory.url(homeDirectory: accountHome).path + "/cmux-501.sock")
    }

    // MARK: - Doors open to macOS

    /// Treelab's terminal is reached from Treelab only: no link, file, Services menu nor script
    /// opens it. cmux keeps upstream's doors.
    @Test func treelabOpensNoDoorToOtherAppsAndCmuxKeepsThem() {
        #expect(!AppBranding.treelab.opensToOtherApps)
        #expect(AppBranding.cmux.opensToOtherApps)
    }

    /// `cmux <folder>` hands its folder to the running app through `open -a`: folders stay
    /// accepted, everything else another program sends is ignored.
    @Test func treelabAcceptsOnlyFoldersFromAnotherProgram() throws {
        let folder = URL(fileURLWithPath: "/Users/test-user/project", isDirectory: true)
        let sent = [
            try #require(URL(string: "https://example.com")),
            try #require(URL(string: "ssh://host")),
            try #require(URL(string: "treelab://workspace/1")),
            URL(fileURLWithPath: "/Users/test-user/run.command", isDirectory: false),
            folder,
        ]
        #expect(AppBranding.treelab.urlsAccepted(fromOtherApps: sent, isDirectory: \.hasDirectoryPath) == [folder])
        #expect(AppBranding.cmux.urlsAccepted(fromOtherApps: sent, isDirectory: \.hasDirectoryPath) == sent)
    }

    // MARK: - Keychain names

    @Test func treelabNamesItsKeychainSecretsAfterItsOwnIdentifier() {
        #expect(AppBranding.treelab.surfaceResumeApprovalsKeychainService == "sh.treelab.app.surface-resume-approvals")
        #expect(AppBranding.treelab.socketControlKeychainService == "sh.treelab.app.socket-control")
    }

    @Test func cmuxKeepsItsUpstreamKeychainNames() {
        #expect(AppBranding.cmux.surfaceResumeApprovalsKeychainService == "com.cmuxterm.app.surface-resume-approvals")
        #expect(AppBranding.cmux.socketControlKeychainService == "com.cmuxterm.app.socket-control")
    }

    // MARK: - Socket control mode

    @Test func onlyTreelabFreezesItsSocketControlMode() {
        #expect(AppBranding.treelab.freezesSocketControlMode)
        #expect(!AppBranding.cmux.freezesSocketControlMode)
        #expect(SocketControlSettings.freezesMode(bundleIdentifier: "sh.treelab.app"))
        #expect(SocketControlSettings.freezesMode(bundleIdentifier: " sh.treelab.app.nightly "))
        #expect(!SocketControlSettings.freezesMode(bundleIdentifier: "com.cmuxterm.app"))
        #expect(!SocketControlSettings.freezesMode(bundleIdentifier: "com.cmuxterm.app.debug.my-tag"))
        #expect(!SocketControlSettings.freezesMode(bundleIdentifier: "com.example.other"))
        // No identifier: the running process's brand (cmux in this test host).
        #expect(SocketControlSettings.freezesMode(bundleIdentifier: nil) == AppBranding.current.freezesSocketControlMode)
        #expect(SocketControlSettings.freezesMode(bundleIdentifier: "") == AppBranding.current.freezesSocketControlMode)
    }

    // MARK: - Names and folders read from the brand

    @Test func treelabRebrandsTranslatedNamesAndCmuxKeepsThem() {
        #expect(AppBranding.treelab.rebranded("À propos de cmux") == "À propos de Treelab")
        #expect(AppBranding.treelab.rebranded("Quitter cmux ?") == "Quitter Treelab ?")
        #expect(AppBranding.cmux.rebranded("Quit cmux") == "Quit cmux")
    }

    @Test func stateDirectoryAndConfigFollowTheGivenBrand() {
        #expect(CmuxStateDirectory.url(homeDirectory: home, branding: .treelab).path
            == "/Users/test-user/.local/state/treelab")
        #expect(CmuxStateDirectory.url(homeDirectory: home, branding: .cmux).path
            == "/Users/test-user/.local/state/cmux")
        #expect(CmuxConfigLocation(home: home, branding: .treelab).userConfigFile.path
            == "/Users/test-user/.config/treelab/cmux.json")
        #expect(CmuxConfigLocation(home: home).userConfigFile.path
            == "/Users/test-user/.config/cmux/cmux.json")
    }

    @Test func nestedHelperAppTakesTheBrandOfTheOutermostApp() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("treelab-nested-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        func makeApp(_ url: URL, identifier: String) throws {
            let contents = url.appendingPathComponent("Contents", isDirectory: true)
            try FileManager.default.createDirectory(
                at: contents.appendingPathComponent("MacOS", isDirectory: true),
                withIntermediateDirectories: true
            )
            let plist: [String: Any] = ["CFBundleIdentifier": identifier, "CFBundlePackageType": "APPL"]
            try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
                .write(to: contents.appendingPathComponent("Info.plist"))
        }
        let app = root.appendingPathComponent("Treelab.app", isDirectory: true)
        let helper = app.appendingPathComponent("Contents/Library/cmux Computer Use.app", isDirectory: true)
        try makeApp(app, identifier: "sh.treelab.app")
        try makeApp(helper, identifier: "com.cmuxterm.cua")

        let helperExecutable = helper.appendingPathComponent("Contents/MacOS/helper")
        #expect(AppBranding.enclosingAppBundleIdentifier(executableURL: helperExecutable) == "sh.treelab.app")
        let cliExecutable = app.appendingPathComponent("Contents/Resources/bin/cmux")
        #expect(AppBranding.enclosingAppBundleIdentifier(executableURL: cliExecutable) == "sh.treelab.app")
    }
}
