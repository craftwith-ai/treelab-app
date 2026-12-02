@testable import CmuxControlSocket
import CmuxFoundation
import Darwin
import Foundation
import Security
import Testing

/// Treelab's launcher app trust on the control socket (access addendum of 2026-12-01).
@Suite("Treelab launcher trust")
struct TreelabLauncherTrustTests {
    private static let user: uid_t = 501
    private static let requirements = ["identifier \"dev.treelab.app\""]

    /// A fake process table: each PID's record, the signed launcher PIDs, and the PIDs whose
    /// record changes after its first read (a PID reused during the signature check).
    private final class ProcessTable: @unchecked Sendable {
        private let lock = NSLock()
        private var records: [pid_t: TreelabLauncherTrust.ProcessRecord]
        private let signed: Set<pid_t>
        private var reusedAfterFirstRead: [pid_t: TreelabLauncherTrust.ProcessRecord]
        private(set) var signatureChecks: [(pid_t, [String])] = []

        init(
            _ records: [pid_t: TreelabLauncherTrust.ProcessRecord],
            signed: Set<pid_t>,
            reusedAfterFirstRead: [pid_t: TreelabLauncherTrust.ProcessRecord] = [:]
        ) {
            self.records = records
            self.signed = signed
            self.reusedAfterFirstRead = reusedAfterFirstRead
        }

        func record(_ pid: pid_t) -> TreelabLauncherTrust.ProcessRecord? {
            lock.withLock {
                let current = records[pid]
                if let replacement = reusedAfterFirstRead.removeValue(forKey: pid) {
                    records[pid] = replacement
                }
                return current
            }
        }

        func satisfies(_ pid: pid_t, _ requirements: [String]) -> Bool {
            lock.withLock {
                signatureChecks.append((pid, requirements))
                return signed.contains(pid)
            }
        }

        var checks: [(pid_t, [String])] { lock.withLock { signatureChecks } }

        func trust(requirements: [String] = TreelabLauncherTrustTests.requirements) -> TreelabLauncherTrust {
            TreelabLauncherTrust(
                requirements: requirements,
                currentUserID: TreelabLauncherTrustTests.user,
                record: { self.record($0) },
                satisfiesRequirements: { self.satisfies($0, $1) }
            )
        }
    }

    private static func record(
        parent: pid_t,
        start: UInt64,
        user: uid_t = TreelabLauncherTrustTests.user
    ) -> TreelabLauncherTrust.ProcessRecord {
        TreelabLauncherTrust.ProcessRecord(parentProcessID: parent, userID: user, startTime: start)
    }

    /// launchd (1) → app (100) → bash, as lab (200) → bundled CLI (300).
    private static func appChain(
        appUser: uid_t = TreelabLauncherTrustTests.user,
        bashStart: UInt64 = 20
    ) -> [pid_t: TreelabLauncherTrust.ProcessRecord] {
        [
            100: record(parent: 1, start: 10, user: appUser),
            200: record(parent: 100, start: bashStart),
            300: record(parent: 200, start: 30),
        ]
    }

    // MARK: - Walk

    @Test func admitsTheLauncherAppItself() {
        let table = ProcessTable(Self.appChain(), signed: [100])
        #expect(table.trust().admits(peerProcessID: 100))
    }

    @Test func admitsAChildOfTheLauncherApp() {
        let table = ProcessTable(Self.appChain(), signed: [100])
        #expect(table.trust().admits(peerProcessID: 200))
    }

    @Test func admitsTheCLIStartedByLabUnderTheLauncherApp() {
        let table = ProcessTable(Self.appChain(), signed: [100])
        #expect(table.trust().admits(peerProcessID: 300))
        #expect(table.checks.map(\.0) == [300, 200, 100])
        #expect(table.checks.allSatisfy { $0.1 == Self.requirements })
    }

    @Test func refusesAChainThatReachesLaunchdWithoutTheApp() {
        let table = ProcessTable(Self.appChain(), signed: [])
        #expect(!table.trust().admits(peerProcessID: 300))
    }

    @Test func stopsAtLaunchdWithoutCheckingIt() {
        // Even a launchd that would meet the requirements is neither checked nor admitted.
        var chain = Self.appChain()
        chain[1] = Self.record(parent: 0, start: 1)
        let table = ProcessTable(chain, signed: [1])
        #expect(!table.trust().admits(peerProcessID: 300))
        #expect(table.checks.map(\.0) == [300, 200, 100])
    }

    @Test func refusesAParentYoungerThanItsChild() {
        // bash (200) started after the CLI (300): PID 200 was reused once the real parent exited.
        let table = ProcessTable(Self.appChain(bashStart: 40), signed: [100])
        #expect(!table.trust().admits(peerProcessID: 300))
    }

    @Test func refusesWhenAnAncestorCannotBeRead() {
        var chain = Self.appChain()
        chain[200] = nil
        let table = ProcessTable(chain, signed: [100])
        #expect(!table.trust().admits(peerProcessID: 300))
    }

    @Test func refusesAnUnreadablePeer() {
        let table = ProcessTable(Self.appChain(), signed: [100])
        #expect(!table.trust().admits(peerProcessID: 999))
    }

    @Test func refusesALauncherAppOfAnotherUser() {
        let table = ProcessTable(Self.appChain(appUser: 502), signed: [100])
        #expect(!table.trust().admits(peerProcessID: 300))
    }

    @Test func refusesALauncherWhosePidWasReusedDuringTheSignatureCheck() {
        let table = ProcessTable(
            Self.appChain(),
            signed: [100],
            reusedAfterFirstRead: [100: Self.record(parent: 1, start: 35)]
        )
        #expect(!table.trust().admits(peerProcessID: 300))
    }

    @Test func refusesASelfParentedProcess() {
        let table = ProcessTable([300: Self.record(parent: 300, start: 30)], signed: [])
        #expect(!table.trust().admits(peerProcessID: 300))
    }

    @Test func refusesLaunchdAndInvalidPeers() {
        let table = ProcessTable([1: Self.record(parent: 0, start: 1)], signed: [1])
        #expect(!table.trust().admits(peerProcessID: 1))
        #expect(!table.trust().admits(peerProcessID: 0))
        #expect(!table.trust().admits(peerProcessID: -5))
    }

    @Test func emptyRequirementsAdmitNothingAndCheckNoSignature() {
        let table = ProcessTable(Self.appChain(), signed: [100])
        #expect(!table.trust(requirements: []).admits(peerProcessID: 300))
        #expect(table.checks.isEmpty)
    }

    @Test func walksAtMostMaximumDepthProcesses() {
        // A straight chain: PID n's parent is n + 1, older; the deepest PID is the launcher.
        func chain(launcherDepth: Int) -> ProcessTable {
            let peer: pid_t = 1_000
            let launcher = peer + pid_t(launcherDepth)
            var records: [pid_t: TreelabLauncherTrust.ProcessRecord] = [:]
            for pid in peer...launcher {
                records[pid] = Self.record(parent: pid + 1, start: UInt64(10_000 - Int(pid)))
            }
            records[launcher] = Self.record(parent: 1, start: UInt64(10_000 - Int(launcher)))
            return ProcessTable(records, signed: [launcher])
        }
        let deepest = TreelabLauncherTrust.maximumDepth - 1
        #expect(chain(launcherDepth: deepest).trust().admits(peerProcessID: 1_000))
        #expect(!chain(launcherDepth: deepest + 1).trust().admits(peerProcessID: 1_000))
    }

    // MARK: - Accepted connection

    @Test func anAcceptedPeerWithItsLaunchTimeUnchangedIsWalked() {
        let table = ProcessTable(Self.appChain(), signed: [100])
        let accepted = SocketPeerProcessStartTime(absoluteTime: 77)
        #expect(table.trust().admits(
            peerProcessID: 300,
            peerProcessStartTime: accepted,
            currentStartTime: { _ in accepted }
        ))
    }

    @Test func anAcceptedPeerWhosePidWasReusedIsRefusedBeforeAnyWalk() {
        let table = ProcessTable(Self.appChain(), signed: [100])
        #expect(!table.trust().admits(
            peerProcessID: 300,
            peerProcessStartTime: SocketPeerProcessStartTime(absoluteTime: 77),
            currentStartTime: { _ in SocketPeerProcessStartTime(absoluteTime: 78) }
        ))
        #expect(!table.trust().admits(
            peerProcessID: 300,
            peerProcessStartTime: SocketPeerProcessStartTime(absoluteTime: 77),
            currentStartTime: { _ in nil }
        ))
        #expect(table.checks.isEmpty)
    }

    @Test func anAcceptedPeerWhosePidIsReusedDuringTheWalkIsRefused() {
        // The peer passes the check before the walk, then exits and a process under the app takes its PID.
        let table = ProcessTable(Self.appChain(), signed: [100])
        let accepted = SocketPeerProcessStartTime(absoluteTime: 77)
        var reads = 0
        let admitted = table.trust().admits(
            peerProcessID: 300,
            peerProcessStartTime: accepted,
            currentStartTime: { _ in
                reads += 1
                return reads == 1 ? accepted : SocketPeerProcessStartTime(absoluteTime: 78)
            }
        )
        #expect(!admitted)
        #expect(reads == 2)
    }

    @Test func anAcceptedPeerWithoutCapturedLaunchTimeIsRefused() {
        let table = ProcessTable(Self.appChain(), signed: [100])
        #expect(!table.trust().admits(
            peerProcessID: 300,
            peerProcessStartTime: nil,
            currentStartTime: { _ in SocketPeerProcessStartTime(absoluteTime: 77) }
        ))
    }

    // MARK: - Brand

    @Test func treelabTrustsItsPrivateAppOnlyWhenTheTeamSignedIt() throws {
        let app = try #require(AppBranding.treelab.trustedLauncherApp)
        #expect(app.signingRequirements == [
            #"anchor apple generic and identifier "dev.treelab.app" and certificate leaf[subject.OU] = "G7Z5T23RVC""#,
        ])
        let live = try #require(TreelabLauncherTrust.live(branding: .treelab))
        #expect(live.requirements == app.signingRequirements)
    }

    /// Any program of the user can sign itself ad hoc with the app's identifier: every requirement
    /// the brand admits must demand Apple's anchor and the team, which an ad hoc signature never has.
    @Test func noTreelabRequirementAdmitsAnAdHocSignature() throws {
        let app = try #require(AppBranding.treelab.trustedLauncherApp)
        #expect(!app.signingRequirements.isEmpty)
        for text in app.signingRequirements {
            #expect(text.hasPrefix("anchor apple generic and "))
            #expect(text.hasSuffix(#" and certificate leaf[subject.OU] = "G7Z5T23RVC""#))
        }
    }

    @Test func upstreamCmuxTrustsNoLauncherApp() {
        #expect(AppBranding.cmux.trustedLauncherApp == nil)
        #expect(TreelabLauncherTrust.live(branding: .cmux) == nil)
    }

    @Test func everyTreelabRequirementParses() throws {
        let app = try #require(AppBranding.treelab.trustedLauncherApp)
        for text in app.signingRequirements {
            var requirement: SecRequirement?
            #expect(SecRequirementCreateWithString(text as CFString, SecCSFlags(), &requirement) == errSecSuccess)
            #expect(requirement != nil)
        }
    }

    @Test func withoutAdHocOnlyTheTeamRequirementRemains() {
        let app = TrustedLauncherApp(
            signingIdentifier: "dev.treelab.app",
            teamIdentifier: "G7Z5T23RVC",
            acceptsAdHocSignature: false
        )
        #expect(app.signingRequirements.count == 1)
        #expect(app.signingRequirements.first?.contains("certificate leaf[subject.OU] = \"G7Z5T23RVC\"") == true)
    }

    @Test func anIdentifierThatCouldAddAClauseYieldsNoRequirement() {
        for (identifier, team) in [
            (#"dev.treelab.app" or anchor apple"#, "G7Z5T23RVC"),
            ("dev.treelab.app", #"G7Z5T23RVC" or identifier "x"#),
            ("", "G7Z5T23RVC"),
            ("dev.treelab.app", ""),
            ("dév.treelab.app", "G7Z5T23RVC"),
        ] {
            let app = TrustedLauncherApp(
                signingIdentifier: identifier,
                teamIdentifier: team,
                acceptsAdHocSignature: true
            )
            #expect(app.signingRequirements.isEmpty)
        }
    }

    // MARK: - Live lookups on this test process

    @Test func liveRecordDescribesThisProcess() throws {
        let record = try #require(TreelabLauncherTrust.liveRecord(of: getpid()))
        #expect(record.parentProcessID == getppid())
        #expect(record.userID == geteuid())
        #expect(record.startTime > 0)
        // Monotonic launch time (a clock set back cannot reorder parent and child), the one the
        // transport captures at accept.
        #expect(record.startTime == SocketTransport().processStartTime(of: getpid())?.absoluteTime)
        let parent = try #require(TreelabLauncherTrust.liveRecord(of: getppid()))
        #expect(parent.startTime <= record.startTime)
        #expect(TreelabLauncherTrust.liveRecord(of: -1) == nil)
        #expect(TreelabLauncherTrust.liveRecord(of: 0) == nil)
    }

    @Test func liveSignatureCheckMatchesOnlyThisProcessIdentifier() throws {
        let identifier = try #require(Self.signingIdentifier(of: getpid()))
        let own = "identifier \"\(identifier)\""
        #expect(TreelabLauncherTrust.liveSatisfies(
            processID: getpid(), signingIdentifier: identifier, requirements: [own]
        ))
        // The identifier pre-check refuses before any requirement is evaluated.
        #expect(!TreelabLauncherTrust.liveSatisfies(
            processID: getpid(), signingIdentifier: "dev.treelab.app", requirements: [own]
        ))
        // A requirement the code does not meet refuses.
        #expect(!TreelabLauncherTrust.liveSatisfies(
            processID: getpid(),
            signingIdentifier: identifier,
            requirements: ["\(own) and certificate leaf[subject.OU] = \"G7Z5T23RVC\""]
        ))
        #expect(!TreelabLauncherTrust.liveSatisfies(
            processID: -1, signingIdentifier: identifier, requirements: [own]
        ))
    }

    /// What any program of the user can make: a copy of a binary signed ad hoc with the app's
    /// identifier. The Security framework, not the requirement text, decides that it meets none of
    /// the requirements the brand admits, while it does meet a bare identifier requirement.
    @Test func anAdHocCopyWithTheAppIdentifierMeetsNoTreelabRequirement() throws {
        let app = try #require(AppBranding.treelab.trustedLauncherApp)
        let files = FileManager.default
        let folder = files.temporaryDirectory.appendingPathComponent("adhoc-\(UUID().uuidString)")
        try files.createDirectory(
            at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700]
        )
        defer { try? files.removeItem(at: folder) }
        let copy = folder.appendingPathComponent("standin")
        try files.copyItem(at: URL(fileURLWithPath: "/usr/bin/true"), to: copy)
        let codesign = Process()
        codesign.executableURL = URL(fileURLWithPath: "/usr/bin/codesign")
        codesign.arguments = ["--force", "--sign", "-", "--identifier", app.signingIdentifier, copy.path]
        codesign.standardOutput = FileHandle.nullDevice
        codesign.standardError = FileHandle.nullDevice
        try codesign.run()
        codesign.waitUntilExit()
        try #require(codesign.terminationStatus == 0)
        var staticCode: SecStaticCode?
        try #require(SecStaticCodeCreateWithPath(copy as CFURL, SecCSFlags(), &staticCode) == errSecSuccess)
        let code = try #require(staticCode)
        #expect(Self.staticCode(code, satisfies: #"identifier "\#(app.signingIdentifier)""#))
        for text in app.signingRequirements {
            #expect(!Self.staticCode(code, satisfies: text), "an ad hoc signature meets \(text)")
        }
    }

    private static func staticCode(_ code: SecStaticCode, satisfies text: String) -> Bool {
        var requirement: SecRequirement?
        guard SecRequirementCreateWithString(text as CFString, SecCSFlags(), &requirement) == errSecSuccess,
              let requirement else { return false }
        return SecStaticCodeCheckValidity(code, SecCSFlags(), requirement) == errSecSuccess
    }

    private static func signingIdentifier(of processID: pid_t) -> String? {
        let attributes = [kSecGuestAttributePid: NSNumber(value: processID)] as CFDictionary
        var code: SecCode?
        var staticCode: SecStaticCode?
        var information: CFDictionary?
        guard SecCodeCopyGuestWithAttributes(nil, attributes, SecCSFlags(), &code) == errSecSuccess,
              let code,
              SecCodeCopyStaticCode(code, SecCSFlags(), &staticCode) == errSecSuccess,
              let staticCode,
              SecCodeCopySigningInformation(staticCode, SecCSFlags(), &information) == errSecSuccess,
              let information = information as NSDictionary? else { return nil }
        return information[kSecCodeInfoIdentifier] as? String
    }
}
