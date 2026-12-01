public import CmuxFoundation
public import Darwin
internal import Foundation
internal import Security

/// Admits a control-socket peer that runs under the brand's trusted launcher app.
///
/// Treelab's private app launches the engine with `open`, so the engine's parent is launchd and
/// neither the app nor what it starts (the bundled CLI, `lab`) descends from the engine: the
/// `cmuxOnly` ancestry check refuses them. This trust walks the peer's parent chain, the peer
/// included, and admits the peer when one process of the chain is the launcher app: run by the
/// same user, and accepted by one of ``TrustedLauncherApp/signingRequirements`` as checked by
/// the Security framework on the running code.
///
/// Fails closed: a process the kernel cannot describe, a parent younger than its child (a PID
/// reused after the parent exited), a chain deeper than ``maximumDepth``, or launchd ends the
/// walk with a refusal. The kernel record of a matching process is read again after its
/// signature check, so a PID reused during the check is refused as well.
public struct TreelabLauncherTrust: Sendable {
    /// One process as the kernel describes it.
    public struct ProcessRecord: Equatable, Sendable {
        /// The parent process ID.
        public let parentProcessID: pid_t
        /// The effective user ID.
        public let userID: uid_t
        /// The continuous absolute launch time (`ri_proc_start_abstime`): `exec` keeps it, PID
        /// reuse changes it, and setting the clock back cannot reorder a parent and its child.
        public let startTime: UInt64

        /// Creates a process record.
        public init(parentProcessID: pid_t, userID: uid_t, startTime: UInt64) {
            self.parentProcessID = parentProcessID
            self.userID = userID
            self.startTime = startTime
        }
    }

    /// The deepest parent chain walked before refusing.
    public static let maximumDepth = 128

    /// The requirements, any one of which admits a process of the chain; empty admits nothing.
    public let requirements: [String]
    private let currentUserID: uid_t
    private let record: @Sendable (pid_t) -> ProcessRecord?
    private let satisfiesRequirements: @Sendable (pid_t, [String]) -> Bool

    /// Creates a trust over injected kernel and code-signing lookups.
    ///
    /// - Parameters:
    ///   - requirements: Code-signing requirements; any one admits a process.
    ///   - currentUserID: The user the engine runs as; a launcher of another user is refused.
    ///   - record: Describes a running process, or `nil` when the kernel cannot.
    ///   - satisfiesRequirements: Whether the running code of a process meets one requirement.
    public init(
        requirements: [String],
        currentUserID: uid_t,
        record: @escaping @Sendable (pid_t) -> ProcessRecord?,
        satisfiesRequirements: @escaping @Sendable (pid_t, [String]) -> Bool
    ) {
        self.requirements = requirements
        self.currentUserID = currentUserID
        self.record = record
        self.satisfiesRequirements = satisfiesRequirements
    }

    /// The trust of a running brand, or `nil` when the brand trusts no launcher app.
    public static func live(branding: AppBranding = .current) -> TreelabLauncherTrust? {
        guard let app = branding.trustedLauncherApp else { return nil }
        let requirements = app.signingRequirements
        guard !requirements.isEmpty else { return nil }
        let signingIdentifier = app.signingIdentifier
        return TreelabLauncherTrust(
            requirements: requirements,
            currentUserID: getuid(),
            record: { liveRecord(of: $0) },
            satisfiesRequirements: { processID, requirements in
                liveSatisfies(
                    processID: processID,
                    signingIdentifier: signingIdentifier,
                    requirements: requirements
                )
            }
        )
    }

    /// The trust of the running brand, or `nil` when it trusts no launcher app (upstream cmux).
    public static let current = live()

    /// Whether the peer of an accepted connection runs under the trusted launcher app.
    ///
    /// Refuses when the peer's launch time was not captured at accept, or no longer matches it
    /// before or after the walk (its PID was reused). Callers keep the verdict for the whole
    /// connection, so the code-signing check runs once per connection.
    ///
    /// - Parameters:
    ///   - peerProcessID: The peer PID captured at accept.
    ///   - peerProcessStartTime: The peer's launch time captured at accept.
    ///   - currentStartTime: Reads a process's launch time now (``SocketTransport/processStartTime(of:)``).
    public func admits(
        peerProcessID: pid_t,
        peerProcessStartTime: SocketPeerProcessStartTime?,
        currentStartTime: (pid_t) -> SocketPeerProcessStartTime?
    ) -> Bool {
        guard let peerProcessStartTime,
              currentStartTime(peerProcessID) == peerProcessStartTime,
              admits(peerProcessID: peerProcessID) else { return false }
        // The walk read the PID again: it must still be the process that connected.
        return currentStartTime(peerProcessID) == peerProcessStartTime
    }

    /// Whether the peer, or one of its ancestors, is the trusted launcher app.
    ///
    /// - Parameter peerProcessID: The peer PID captured when the socket was accepted.
    public func admits(peerProcessID: pid_t) -> Bool {
        guard !requirements.isEmpty, peerProcessID > 1,
              var currentRecord = record(peerProcessID) else { return false }
        var current = peerProcessID
        for _ in 0..<Self.maximumDepth {
            if currentRecord.userID == currentUserID,
               satisfiesRequirements(current, requirements),
               let recheck = record(current),
               recheck.startTime == currentRecord.startTime,
               recheck.userID == currentRecord.userID {
                return true
            }
            let parent = currentRecord.parentProcessID
            guard parent > 1, parent != current,
                  let parentRecord = record(parent),
                  parentRecord.startTime <= currentRecord.startTime else { return false }
            current = parent
            currentRecord = parentRecord
        }
        return false
    }

    private static let transport = SocketTransport()

    /// The kernel's record of a process: parent and user via `sysctl(KERN_PROC_PID)`, launch
    /// time via `proc_pid_rusage` (``SocketTransport/processStartTime(of:)``).
    static func liveRecord(of processID: pid_t) -> ProcessRecord? {
        guard processID > 0 else { return nil }
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.size
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, processID]
        guard sysctl(&mib, 4, &info, &size, nil, 0) == 0,
              size == MemoryLayout<kinfo_proc>.size,
              info.kp_proc.p_pid == processID,
              let start = transport.processStartTime(of: processID) else { return nil }
        return ProcessRecord(
            parentProcessID: info.kp_eproc.e_ppid,
            userID: info.kp_eproc.e_ucred.cr_uid,
            startTime: start.absoluteTime
        )
    }

    /// Whether the running code of a process carries `signingIdentifier` and meets one requirement.
    ///
    /// The identifier is read first from the code's signature, without validation, so the
    /// processes of a chain that are not the launcher (shells, the CLI) cost no validation.
    static func liveSatisfies(
        processID: pid_t,
        signingIdentifier: String,
        requirements: [String]
    ) -> Bool {
        let attributes = [kSecGuestAttributePid: NSNumber(value: processID)] as CFDictionary
        var dynamicCode: SecCode?
        guard SecCodeCopyGuestWithAttributes(nil, attributes, SecCSFlags(), &dynamicCode) == errSecSuccess,
              let dynamicCode else { return false }
        var staticCode: SecStaticCode?
        guard SecCodeCopyStaticCode(dynamicCode, SecCSFlags(), &staticCode) == errSecSuccess,
              let staticCode else { return false }
        var information: CFDictionary?
        guard SecCodeCopySigningInformation(staticCode, SecCSFlags(), &information) == errSecSuccess,
              let information = information as NSDictionary?,
              information[kSecCodeInfoIdentifier] as? String == signingIdentifier else { return false }
        for text in requirements {
            var requirement: SecRequirement?
            guard SecRequirementCreateWithString(text as CFString, SecCSFlags(), &requirement) == errSecSuccess,
                  let requirement else { continue }
            if SecCodeCheckValidity(dynamicCode, SecCSFlags(), requirement) == errSecSuccess {
                return true
            }
        }
        return false
    }
}
