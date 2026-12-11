public import Darwin
public import Foundation

/// The names and per-user locations that tell the Treelab fork apart from upstream cmux.
///
/// Treelab is built from this repository with the bundle identifier `sh.treelab.app` and
/// runs beside the user's own cmux. The helpers that derive the control socket, its marker
/// files and the state folders read these values, so the two apps never share runtime state.
///
/// Upstream identifiers (`com.cmuxterm.app` and its `com.cmuxterm.app.*` variants) keep the
/// upstream values unchanged. Every other identifier, an unknown one included, resolves to
/// Treelab: a build of this fork never falls back to cmux's stable socket.
public struct AppBranding: Equatable, Sendable {
    /// The name shown in the Dock, the menus and the About panel.
    public let displayName: String
    /// The stable bundle identifier of this brand.
    public let bundleIdentifier: String
    /// The folder name under `~/.local/state` and `~/.config`.
    public let directoryName: String
    /// The folder name under `~/Library/Application Support` (Treelab uses its bundle identifier,
    /// the folder upstream already uses for bundle-scoped stores).
    public let applicationSupportDirectoryName: String
    /// The prefix of the socket files and of the `/tmp` marker (`<prefix>.sock`).
    public let socketPrefix: String
    /// The URL scheme the app registers (`<scheme>://`).
    public let urlScheme: String
    /// Managed-device policy keys this brand forces in code, as if a configuration profile set
    /// them to `true` (the raw values of `ManagedDevicePolicyKey` in CmuxSettings).
    ///
    /// Treelab cuts every Manaflow service and measurement tool this way: Cloud, remote control,
    /// Iroh relays, device discovery and incoming device access, telemetry (PostHog, Sentry and
    /// the remote feature flags), automatic updates and AI credential upload. SSH and Mosh stay
    /// (`DisableRemoteConnections` is not forced). Upstream cmux forces nothing.
    public let forcedManagedPolicyKeys: Set<String>
    /// Whether the app offers Manaflow's services in its interface: account and sign-in,
    /// the Pro offer, feedback, update checks, and the Settings sections for mobile, Cloud,
    /// devices and networking. Treelab hides those entries (their code stays).
    public let offersManaflowServices: Bool
    /// Whether macOS and other programs may open the app: web, SSH and deep links, "Open With",
    /// the Services menu, AppleScript, and the commands that lead there (default terminal, copied
    /// links). Treelab's terminal is reached from Treelab only, so it keeps these doors shut (their
    /// code stays); `scripts/treelab/app-doors.py` removes their declarations from the built app.
    public let opensToOtherApps: Bool
    /// The accent of the app's own chrome (`#RRGGBB` for light and dark appearances), drawn in the
    /// default accent mode. `nil` keeps upstream's cmux blue.
    public let accentHex: AppearancePair?
    /// The terminal themes applied when the user has set no theme and no terminal color (the
    /// light theme in a light appearance, the dark one otherwise). `nil` keeps upstream's.
    public let defaultTerminalThemeNames: AppearancePair?
    /// Whether the About panel credits upstream cmux by Manaflow under the GPL.
    public let creditsUpstream: Bool
    /// The launcher app whose process tree the control socket admits in `cmuxOnly` mode, or `nil`.
    ///
    /// Treelab's private app launches this engine with `open` (its parent is launchd), then drives
    /// it through the bundled CLI and the `lab` it starts: none of them descends from the engine.
    /// Upstream cmux trusts no launcher app.
    public let trustedLauncherApp: TrustedLauncherApp?
    /// Whether the control socket stays in `cmuxOnly` whatever the environment
    /// (`CMUX_SOCKET_MODE`, `CMUX_SOCKET_ENABLE`), the stored preference or `cmux.json` asks.
    ///
    /// Treelab's private app drives the engine in that mode only, so nothing widens the socket and
    /// nothing turns it off; a configuration profile still forces `cmuxOnly` or `off`. Upstream cmux
    /// keeps every mode and override.
    public let freezesSocketControlMode: Bool
    private let helpSite: HelpSite
    private let userStateLocation: UserStateLocation

    private enum HelpSite: Equatable, Sendable { case cmux, treelab }

    /// Where ``userStateDirectory(homeDirectory:)`` lives.
    private enum UserStateLocation: Equatable, Sendable {
        /// A folder directly under the home directory (upstream's `~/.cmuxterm`).
        case homeFolder(String)
        /// The brand's ``stateDirectory(homeDirectory:)``.
        case stateDirectory
    }

    /// A value for the light appearance and one for the dark appearance.
    public struct AppearancePair: Equatable, Sendable {
        public let light: String
        public let dark: String

        public init(light: String, dark: String) {
            self.light = light
            self.dark = dark
        }

        /// The value for a light (`false`) or dark (`true`) appearance.
        public func value(isDark: Bool) -> String { isDark ? dark : light }
    }

    /// Where the Help menus and the About panel send the user.
    public struct HelpLinks: Equatable, Sendable {
        /// The user guide.
        public let docs: URL
        /// What changed in each release.
        public let changelog: URL
        /// Where to ask for help or report a problem.
        public let support: URL
        /// The source repository.
        public let source: URL
        /// The community chat, or `nil` when the brand has none (its menu entry is hidden).
        public let community: URL?

        /// The source repository's page for one commit.
        public func commit(_ hash: String) -> URL? {
            URL(string: "\(source.absoluteString)/commit/\(hash)")
        }
    }

    /// The help links for the app's display language (`fr`, `en`, `ja`, `pt-BR`…; `nil` = English).
    public func helpLinks(languageCode: String?) -> HelpLinks {
        switch helpSite {
        case .cmux: return Self.cmuxHelpLinks
        case .treelab: return Self.treelabHelpLinks(languageCode: languageCode)
        }
    }

    /// The help links for the language the app is displayed in.
    public var helpLinks: HelpLinks {
        helpLinks(languageCode: Bundle.main.preferredLocalizations.first)
    }

    private static let cmuxHelpLinks = HelpLinks(
        docs: URL(string: "https://cmux.com/docs")!,
        changelog: URL(string: "https://cmux.com/docs/changelog")!,
        support: URL(string: "https://github.com/manaflow-ai/cmux/issues")!,
        source: URL(string: "https://github.com/manaflow-ai/cmux")!,
        community: URL(string: "https://discord.gg/xsgFEVrWCZ")!
    )

    /// treelab.sh in French or English (the site's two languages); its release notes exist in
    /// English only. Source on GitHub, no community chat.
    private static func treelabHelpLinks(languageCode: String?) -> HelpLinks {
        let site = (languageCode?.lowercased().hasPrefix("fr") ?? false) ? "fr" : "en"
        return HelpLinks(
            docs: URL(string: "https://treelab.sh/\(site)/guide/")!,
            changelog: URL(string: "https://treelab.sh/en/whats-new/")!,
            support: URL(string: "https://treelab.sh/\(site)/support/")!,
            source: URL(string: "https://github.com/craftwith-ai/treelab-app")!,
            community: nil
        )
    }

    /// Upstream cmux, values unchanged.
    public static let cmux = AppBranding(
        displayName: "cmux",
        bundleIdentifier: "com.cmuxterm.app",
        directoryName: "cmux",
        applicationSupportDirectoryName: "cmux",
        socketPrefix: "cmux",
        urlScheme: "cmux",
        forcedManagedPolicyKeys: [],
        offersManaflowServices: true,
        opensToOtherApps: true,
        accentHex: nil,
        defaultTerminalThemeNames: nil,
        creditsUpstream: false,
        trustedLauncherApp: nil,
        freezesSocketControlMode: false,
        helpSite: .cmux,
        userStateLocation: .homeFolder(".cmuxterm")
    )

    /// The Treelab fork.
    public static let treelab = AppBranding(
        displayName: "Treelab",
        bundleIdentifier: "sh.treelab.app",
        directoryName: "treelab",
        applicationSupportDirectoryName: "sh.treelab.app",
        socketPrefix: "treelab",
        urlScheme: "treelab",
        forcedManagedPolicyKeys: [
            "DisableCloud",
            "DisableRemoteControl",
            "DisableIrohNetworking",
            "DisableDeviceDiscovery",
            "DisableIncomingDeviceAccess",
            "DisableTelemetry",
            "DisableAutoUpdate",
            "DisableAICredentialUpload",
        ],
        offersManaflowServices: false,
        opensToOtherApps: false,
        // treelab.sh's green on dark; a darker green reads on light chrome (6.35:1 on white).
        accentHex: AppearancePair(light: "#3D6B0F", dark: "#B6F27A"),
        // Shipped in Contents/Resources/ghostty/themes by scripts/treelab/build.sh.
        defaultTerminalThemeNames: AppearancePair(light: "Treelab Light", dark: "Treelab"),
        creditsUpstream: true,
        // Treelab's private app (engine contract v1, access addendum of 2026-12-01).
        trustedLauncherApp: TrustedLauncherApp(
            signingIdentifier: "dev.treelab.app",
            teamIdentifier: "G7Z5T23RVC"
        ),
        freezesSocketControlMode: true,
        helpSite: .treelab,
        // Beside its socket, never in the user's cmux folder (lane dossier-cmuxterm, 2026-12-01).
        userStateLocation: .stateDirectory
    )

    /// The URLs the app acts on among those another program asks it to open: all of them, or folders
    /// only for a brand that does not open to other apps (`cmux <folder>` hands its folder to the
    /// running app through `open -a`).
    ///
    /// - Parameters:
    ///   - urls: What the other program sent, in order.
    ///   - isDirectory: Whether a URL is a folder on disk.
    /// - Returns: The accepted URLs, in order.
    public func urlsAccepted(fromOtherApps urls: [URL], isDirectory: (URL) -> Bool) -> [URL] {
        opensToOtherApps ? urls : urls.filter { $0.isFileURL && isDirectory($0) }
    }

    /// The About panel's line crediting upstream cmux by Manaflow under the GPL, in the app's
    /// language (`Treelab.xcstrings`), or `nil` when the brand does not credit upstream.
    public var upstreamCreditLine: String? {
        guard creditsUpstream else { return nil }
        let english = "Based on cmux by Manaflow — GPL-3.0-or-later"
        guard let bundle = CmuxFoundationLocalization.bundle else { return english }
        return String(
            localized: "treelab.about.upstreamCredit",
            defaultValue: String.LocalizationValue(stringLiteral: english),
            table: "Treelab",
            bundle: bundle
        )
    }

    /// The About panel's copyright line ("© 2026 Treelab"), or `nil` for upstream cmux, whose
    /// copyright comes from its Info.plist.
    public var copyrightLine: String? {
        helpSite == .treelab ? "© 2026 \(displayName)" : nil
    }

    /// The title of the Help entry that leads to ``HelpLinks/support``, in the app's language,
    /// or `nil` to keep upstream's "GitHub Issues" (its support link is the issue tracker).
    public var supportMenuTitle: String? {
        guard helpSite == .treelab else { return nil }
        guard let bundle = CmuxFoundationLocalization.bundle else { return "Support" }
        return String(localized: "treelab.help.support", defaultValue: "Support", table: "Treelab", bundle: bundle)
    }

    /// The stable socket file name inside ``stateDirectory(homeDirectory:)``.
    public var socketFileName: String { "\(socketPrefix).sock" }

    /// The per-user stable socket file name, used when the shared one is taken.
    public func userScopedSocketFileName(currentUserID: uid_t) -> String {
        "\(socketPrefix)-\(currentUserID).sock"
    }

    /// The legacy stable socket path under `/tmp`.
    public var legacyTmpSocketPath: String { "/tmp/\(socketPrefix).sock" }

    /// The legacy per-user stable socket path under `/tmp`.
    public func legacyUserScopedTmpSocketPath(currentUserID: uid_t) -> String {
        "/tmp/\(userScopedSocketFileName(currentUserID: currentUserID))"
    }

    /// The `/tmp` marker that records the stable build's last socket path.
    public var tmpMarkerPath: String { "/tmp/\(socketPrefix)-last-socket-path" }

    /// The control-plane state folder: `<home>/.local/state/<directoryName>`.
    public func stateDirectory(homeDirectory: URL) -> URL {
        homeDirectory
            .appendingPathComponent(".local", isDirectory: true)
            .appendingPathComponent("state", isDirectory: true)
            .appendingPathComponent(directoryName, isDirectory: true)
    }

    /// The user configuration folder: `<home>/.config/<directoryName>`.
    public func configDirectory(homeDirectory: URL) -> URL {
        homeDirectory
            .appendingPathComponent(".config", isDirectory: true)
            .appendingPathComponent(directoryName, isDirectory: true)
    }

    /// ``configDirectory(homeDirectory:)`` written from `~` (`~/.config/cmux`, `~/.config/treelab`),
    /// for messages and for the CLI paths it expands back.
    public var configDirectoryDisplayPath: String { "~/.config/\(directoryName)" }

    /// The folder of the agent and terminal working files: per-pane command shims, Claude
    /// settings, agent session stores, the event log, automation rules and the CLI's own state.
    ///
    /// Upstream cmux keeps `<home>/.cmuxterm`; Treelab uses its ``stateDirectory(homeDirectory:)``
    /// so it never writes in the folder of a cmux running beside it.
    ///
    /// - Parameter homeDirectory: The user's home directory (injected, never read from `HOME`).
    /// - Returns: The folder URL; callers create it on first write.
    public func userStateDirectory(homeDirectory: URL) -> URL {
        switch userStateLocation {
        case .homeFolder(let name):
            return homeDirectory.appendingPathComponent(name, isDirectory: true)
        case .stateDirectory:
            return stateDirectory(homeDirectory: homeDirectory)
        }
    }

    /// ``userStateDirectory(homeDirectory:)`` written from `~`, for messages and help
    /// (`~/.cmuxterm`, `~/.local/state/treelab`).
    public var userStateDirectoryDisplayPath: String {
        switch userStateLocation {
        case .homeFolder(let name):
            return "~/\(name)"
        case .stateDirectory:
            return "~/.local/state/\(directoryName)"
        }
    }

    /// Puts this brand's folders in a text that names upstream's: `~/.cmuxterm`, `~/.config/cmux`,
    /// `~/.local/state/cmux` (and its `cmux.sock`), `~/.cache/cmux`, and `~/Library/Logs`,
    /// `Caches` and `Application Support/cmux` (with flat logs such as `cmux-update.log`).
    ///
    /// Help, settings, messages and agent prompts keep upstream's folders in their source text and
    /// translations; this shows, at display time, the folders the running brand really uses. A
    /// folder changes only when written from `~` and not followed by a letter, a digit or `_`, so
    /// `~/.config/cmuxfoo`, project `.cmux/` files and file names such as `cmux.json` stay.
    /// Upstream cmux gets the text unchanged.
    public func withOwnFolders(_ text: String) -> String {
        let replacements = zip(Self.cmux.displayedFolders, displayedFolders).filter { $0.0 != $0.1 }
        guard !replacements.isEmpty, text.contains("~") else { return text }
        var result = ""
        var rest = text[...]
        while let tilde = rest.firstIndex(of: "~") {
            result += rest[..<tilde]
            let candidate = rest[tilde...]
            if let (upstream, own) = replacements.first(where: { upstream, _ in
                candidate.hasPrefix(upstream) && Self.endsFolderName(candidate.dropFirst(upstream.count).first)
            }) {
                result += own
                rest = candidate.dropFirst(upstream.count)
            } else {
                result.append("~")
                rest = candidate.dropFirst()
            }
        }
        result += rest
        return result
    }

    /// This brand's folders written from `~`, most specific first, in the order
    /// ``withOwnFolders(_:)`` matches them against upstream's.
    private var displayedFolders: [String] {
        [
            "~/.local/state/\(directoryName)/\(socketFileName)",
            userStateDirectoryDisplayPath,
            configDirectoryDisplayPath,
            "~/.cache/\(directoryName)",
            "~/.local/state/\(directoryName)",
            "~/Library/Logs/\(applicationSupportDirectoryName)",
            "~/Library/Caches/\(applicationSupportDirectoryName)",
            "~/Library/Application Support/\(applicationSupportDirectoryName)",
        ]
    }

    /// Whether `next`, the character after a folder name, ends it (`cmux/`, `cmux-update.log`),
    /// rather than continuing a longer name (`cmuxfoo`, `cmux_old`).
    private static func endsFolderName(_ next: Character?) -> Bool {
        guard let next else { return true }
        return !(next.isLetter || next.isNumber || next == "_")
    }

    /// The environment variable that gives the terminal scripts (shell integrations, agent
    /// wrappers) the working folder; they fall back to upstream's `~/.cmuxterm` without it.
    public static let userStateDirectoryEnvironmentKey = "CMUX_USER_STATE_DIR"

    /// The terminal environment entry naming ``userStateDirectory(homeDirectory:)``.
    public func userStateDirectoryEnvironment(homeDirectory: URL) -> [String: String] {
        [Self.userStateDirectoryEnvironmentKey: userStateDirectory(homeDirectory: homeDirectory).path]
    }

    /// The keychain service of the secret that signs approved resume commands:
    /// `<bundleIdentifier>.surface-resume-approvals`.
    ///
    /// Named after the app so Treelab never shares an entry with a cmux running beside it.
    public var surfaceResumeApprovalsKeychainService: String {
        "\(bundleIdentifier).surface-resume-approvals"
    }

    /// The keychain service of the legacy control-socket password: `<bundleIdentifier>.socket-control`.
    ///
    /// The launch migration reads this entry, copies it to the password file, then deletes it, and
    /// the CLI reads it as a last resort; named after the app, Treelab never reaches cmux's entry.
    public var socketControlKeychainService: String {
        "\(bundleIdentifier).socket-control"
    }

    /// The Application Support folder of this brand inside `applicationSupport`.
    public func applicationSupportDirectory(in applicationSupport: URL) -> URL {
        applicationSupport.appendingPathComponent(applicationSupportDirectoryName, isDirectory: true)
    }

    /// The log folder of this brand inside `~/Library/Logs` (`logs`): upstream's `Logs/cmux`,
    /// Treelab's `Logs/sh.treelab.app`, named like ``applicationSupportDirectory(in:)``.
    public func logsDirectory(in logs: URL) -> URL {
        logs.appendingPathComponent(applicationSupportDirectoryName, isDirectory: true)
    }

    /// A log file kept directly in `~/Library/Logs` (`logs`):
    /// `<applicationSupportDirectoryName>-<name>.log` (upstream's `cmux-update.log`).
    public func logFile(named name: String, in logs: URL) -> URL {
        logs.appendingPathComponent("\(applicationSupportDirectoryName)-\(name).log", isDirectory: false)
    }

    /// The cache folder of this brand inside `~/Library/Caches` (`caches`): upstream's
    /// `Caches/cmux`, Treelab's `Caches/sh.treelab.app`.
    public func cachesDirectory(in caches: URL) -> URL {
        caches.appendingPathComponent(applicationSupportDirectoryName, isDirectory: true)
    }

    /// The command-line cache folder: `<home>/.cache/<directoryName>`.
    public func dotCacheDirectory(homeDirectory: URL) -> URL {
        homeDirectory
            .appendingPathComponent(".cache", isDirectory: true)
            .appendingPathComponent(directoryName, isDirectory: true)
    }

    /// The state folder of this brand under an explicit `$XDG_STATE_HOME`: `<xdgStateHome>/<directoryName>`.
    public func stateDirectory(xdgStateHome: URL) -> URL {
        xdgStateHome.appendingPathComponent(directoryName, isDirectory: true)
    }

    /// A reverse-DNS identifier beside this brand's bundle identifier: its last component
    /// replaced by `name` (`com.cmuxterm.simulator-tools`, `sh.treelab.simulator-tools`).
    public func siblingIdentifier(named name: String) -> String {
        var components = bundleIdentifier.split(separator: ".", omittingEmptySubsequences: false)
        if components.count > 1 { components.removeLast() }
        return (components + [Substring(name)]).joined(separator: ".")
    }

    /// Puts this brand's name in a translated string that names the upstream app.
    ///
    /// Menus and dialogs keep their translations (`"À propos de cmux"`) and show this
    /// brand's name (`"À propos de Treelab"`). Upstream cmux gets the text unchanged.
    public func rebranded(_ text: String) -> String {
        self == .cmux ? text : text.replacingOccurrences(of: Self.cmux.displayName, with: displayName)
    }

    /// Whether `bundleIdentifier` is upstream cmux or one of its variants.
    public static func isUpstreamIdentifier(_ bundleIdentifier: String?) -> Bool {
        guard let identifier = normalized(bundleIdentifier) else { return false }
        return identifier == cmux.bundleIdentifier || identifier.hasPrefix(cmux.bundleIdentifier + ".")
    }

    /// Whether `bundleIdentifier` is Treelab or one of its variants.
    public static func isTreelabIdentifier(_ bundleIdentifier: String?) -> Bool {
        guard let identifier = normalized(bundleIdentifier) else { return false }
        return identifier == treelab.bundleIdentifier || identifier.hasPrefix(treelab.bundleIdentifier + ".")
    }

    /// The brand of a bundle identifier: cmux for upstream identifiers, Treelab otherwise.
    ///
    /// - Parameter bundleIdentifier: Any bundle identifier, or `nil`.
    /// - Returns: ``cmux`` for `com.cmuxterm.app` and its variants, ``treelab`` for anything else.
    public static func resolve(bundleIdentifier: String?) -> AppBranding {
        isUpstreamIdentifier(bundleIdentifier) ? .cmux : .treelab
    }

    /// The brand of the running process.
    ///
    /// Treelab when the process belongs to a Treelab bundle (its own app, or the app that
    /// contains this executable, like the bundled CLI) or has no bundle identity at all.
    /// Upstream cmux otherwise, which keeps upstream values for cmux builds and test hosts.
    public static let current: AppBranding = processBranding(
        mainBundleIdentifier: Bundle.main.bundleIdentifier,
        enclosingAppBundleIdentifier: enclosingAppBundleIdentifier(executableURL: Bundle.main.executableURL)
    )

    /// Decides the process brand from its identities (pure, for tests).
    ///
    /// - Parameters:
    ///   - mainBundleIdentifier: `Bundle.main.bundleIdentifier`.
    ///   - enclosingAppBundleIdentifier: The identifier of the `.app` that contains the executable.
    /// - Returns: The process brand.
    public static func processBranding(
        mainBundleIdentifier: String?,
        enclosingAppBundleIdentifier: String?
    ) -> AppBranding {
        let identities = [enclosingAppBundleIdentifier, mainBundleIdentifier].compactMap(normalized)
        if identities.isEmpty || identities.contains(where: isTreelabIdentifier) {
            return .treelab
        }
        return .cmux
    }

    /// The identifier of the outermost `.app` bundle that contains `executableURL`.
    ///
    /// Outermost, so a helper app nested in Treelab (`Contents/Library/*.app`) shares its brand.
    public static func enclosingAppBundleIdentifier(executableURL: URL?) -> String? {
        guard var url = executableURL?.resolvingSymlinksInPath() else { return nil }
        var outermost: String?
        while url.pathComponents.count > 1 {
            url = url.deletingLastPathComponent()
            if url.pathExtension == "app", let identifier = Bundle(url: url)?.bundleIdentifier {
                outermost = identifier
            }
        }
        return outermost
    }

    private static func normalized(_ value: String?) -> String? {
        guard let value else { return nil }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}
