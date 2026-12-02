import CmuxCore
import Foundation

extension CmuxTopProcessSampler {
    /// Adds missing fields to the same census without repeating its resource reads.
    func enrich(_ capture: CmuxTopProcessCapture, fields: CmuxTopProcessFields) throws -> CmuxTopProcessCapture {
        let missing = fields.subtracting(capture.fields)
        guard !missing.isEmpty else { return capture }
        let resourcesByPID: [Int: CmuxTopProcessInfo]
        if missing.contains(.resources) {
            resourcesByPID = Dictionary(uniqueKeysWithValues: processRecords(
                from: capture.listing.processes, includeResources: true
            ).map { ($0.pid, $0) })
        } else { resourcesByPID = [:] }
        var records: [CmuxTopProcessInfo] = []
        records.reserveCapacity(capture.snapshot.processesByPID.count)
        var missingCount = capture.snapshot.enumerationMissingProcessCount
        let readsIdentitySensitiveData = missing.contains(.details) || missing.contains(.scope)
        // Records of processes whose identity only the process table can tell (other users,
        // zombies): checked together after every read, by one table read instead of a walk each.
        var awaitingConfirmation: [(index: Int, key: CmuxTopProcessScopeCacheKey)] = []
        for bsd in capture.listing.processes {
            try Task.checkCancellation()
            let pid = Int(bsd.pbi_pid)
            guard let process = capture.snapshot.process(pid: pid) else { continue }
            let resources = missing.contains(.resources) ? resourcesByPID[pid] : process
            // A process that exited after the listing is absent, not unreadable:
            // only a live process we failed to read leaves the census incomplete.
            // A reused PID is still live and still counts as missing.
            guard let resources else {
                if !reader.processHasExited(pid: pid) { missingCount += 1 }
                continue
            }
            let key = CmuxTopProcessSnapshot.scopeCacheKey(from: bsd)
            // Before the reads, only to skip a process already gone: the check after them is the proof.
            guard !readsIdentitySensitiveData || reader.identity(pid: pid, key: key) != .different else {
                if !reader.processHasExited(pid: pid) { missingCount += 1 }
                continue
            }
            let name = missing.contains(.details)
                ? reader.processName(pid: pid, fallback: process.name) : process.name
            let path = missing.contains(.details) ? reader.processPath(pid: pid) : process.path
            // The scope memory trusts a remembered scope only while the executable is unchanged:
            // the path is read in this pass, before the scope, so an exec since then is seen.
            let scope: CmuxTopProcessScope? = if missing.contains(.scope) {
                reader.scope(
                    for: pid, key: key,
                    executablePath: missing.contains(.details) ? path : reader.processPath(pid: pid)
                )
            } else { nil }
            let identityAfterReads: CmuxTopProcessIdentityCheck =
                readsIdentitySensitiveData ? reader.identity(pid: pid, key: key) : .same
            guard identityAfterReads != .different else {
                if !reader.processHasExited(pid: pid) { missingCount += 1 }
                continue
            }
            if identityAfterReads == .hidden { awaitingConfirmation.append((records.count, key)) }
            records.append(CmuxTopProcessInfo(
                pid: pid, processIdentity: process.processIdentity,
                parentPID: process.parentPID, name: name, path: path,
                ttyDevice: process.ttyDevice,
                cmuxWorkspaceID: missing.contains(.scope) ? scope?.workspaceID : process.cmuxWorkspaceID,
                cmuxSurfaceID: missing.contains(.scope) ? scope?.surfaceID : process.cmuxSurfaceID,
                cmuxAttributionReason: missing.contains(.scope) ? scope?.attributionReason : process.cmuxAttributionReason,
                processGroupID: process.processGroupID, terminalProcessGroupID: process.terminalProcessGroupID,
                cpuPercent: resources.cpuPercent, memoryBytes: resources.memoryBytes, memorySource: resources.memorySource,
                residentBytes: resources.residentBytes, residentMemorySource: resources.residentMemorySource,
                virtualBytes: resources.virtualBytes, threadCount: resources.threadCount
            ))
        }
        if !awaitingConfirmation.isEmpty {
            // Same PID and birth after the reads: the data came from that process. Otherwise the
            // PID was reused or the process exited during the census, exactly as a failed check.
            let confirmed = reader.confirmHidden(awaitingConfirmation.map(\.key))
            var dropped = Set<Int>()
            for (index, key) in awaitingConfirmation where !confirmed.contains(key) {
                dropped.insert(index)
                if !reader.processHasExited(pid: key.pid) { missingCount += 1 }
            }
            if !dropped.isEmpty {
                records = records.indices.filter { !dropped.contains($0) }.map { records[$0] }
            }
        }
        if missing.contains(.scope) {
            reader.retainScopes(for: Set(capture.listing.processes.map { CmuxTopProcessSnapshot.scopeCacheKey(from: $0) }))
        }
        let combined = capture.fields.union(missing)
        let snapshot = CmuxTopProcessSnapshot(
            processes: records, sampledAt: capture.snapshot.sampledAt,
            includesProcessDetails: combined.contains(.details), includesCMUXScope: combined.contains(.scope),
            includesResources: combined.contains(.resources),
            enumerationIsComplete: capture.snapshot.enumerationIsComplete && missingCount == 0,
            enumerationMissingProcessCount: missingCount
        )
        return CmuxTopProcessCapture(listing: capture.listing, snapshot: snapshot, fields: combined)
    }
}
