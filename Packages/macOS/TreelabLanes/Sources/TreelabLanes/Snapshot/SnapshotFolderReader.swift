public import Foundation

/// Reads the folder lab keeps for Treelab (`~/.lab/state/app-snapshot`): `version`, then
/// `projects/<project>/project` and `projects/<project>/lanes/<lane>`.
///
/// Every file goes through ``SnapshotFileGate``; folder entries whose name is not a safe
/// ``LabName`` are skipped. A refused file is reported, never half-read.
public struct SnapshotFolderReader: Sendable {
    /// The snapshot folder.
    public let folder: URL
    private let gate: SnapshotFileGate
    private let versionGate: LabVersionGate
    private let parser = KeyValueBlockParser()
    /// Accepted reads by file, shared by the copies of this reader (the service keeps one).
    private let memory = SnapshotReadMemory()

    /// What one read found.
    public struct Result: Sendable, Equatable {
        /// lab's version.
        public var labVersion: String
        /// Projects read.
        public var projects: [ProjectRecord]
        /// Lanes read, enriched with `permanent` and `waitingSince`.
        public var lanes: [LaneRecord]
        /// Files refused by the gate, with the reason (shown in the window).
        public var refused: [String: SnapshotFileRefusal]
    }

    /// Creates a reader.
    /// - Parameters:
    ///   - folder: the snapshot folder.
    ///   - gate: the file checks.
    ///   - versionGate: the accepted lab versions.
    public init(folder: URL, gate: SnapshotFileGate = SnapshotFileGate(), versionGate: LabVersionGate = LabVersionGate()) {
        self.folder = folder
        self.gate = gate
        self.versionGate = versionGate
    }

    /// Reads the whole folder. A file unchanged since its last accepted read (same ``SnapshotFileGate``
    /// fingerprint) is taken from memory; any other goes through the gate.
    /// - Returns: projects and lanes.
    /// - Throws: ``LanesProblem`` when the version is unknown or the folder itself is refused.
    public func read() throws -> Result {
        var met: Set<String> = []
        let versionText: String
        do {
            versionText = try remembered(folder.appendingPathComponent("version", isDirectory: false), within: folder, &met) { $0 }
        } catch let refusal as SnapshotFileRefusal {
            if refusal == .missing { throw LanesProblem.unknownLabVersion("") }
            throw LanesProblem.refusedFile(path: "version", reason: refusal)
        }
        let version = try versionGate.check(versionText)
        var projects: [ProjectRecord] = []
        var lanes: [LaneRecord] = []
        var refused: [String: SnapshotFileRefusal] = [:]
        let projectsFolder = folder.appendingPathComponent("projects", isDirectory: true)
        for name in entries(of: projectsFolder) {
            let projectFolder = projectsFolder.appendingPathComponent(name, isDirectory: true)
            if let project = readBlock(projectFolder.appendingPathComponent("project", isDirectory: false), &refused, &met).flatMap(ProjectRecord.init(block:)),
               project.project == name {
                projects.append(project)
                let lanesFolder = projectFolder.appendingPathComponent("lanes", isDirectory: true)
                for laneName in entries(of: lanesFolder) {
                    guard var lane = readBlock(lanesFolder.appendingPathComponent(laneName, isDirectory: false), &refused, &met).flatMap(LaneRecord.init(block:)),
                          lane.project == name, lane.lane == laneName else { continue }
                    enrich(&lane, root: project.root, &met)
                    lanes.append(lane)
                }
            }
        }
        memory.keep(only: met)
        return Result(labVersion: version, projects: projects, lanes: lanes, refused: refused)
    }

    /// The files whose last accepted read is remembered (tests check the memory stays bounded).
    var rememberedPaths: Set<String> { memory.paths }

    /// `file`'s value from its last accepted read when its fingerprint has not moved, otherwise
    /// from a read through the gate, then remembered.
    private func remembered<Value: Sendable>(
        _ file: URL, within folder: URL, _ met: inout Set<String>, parse: (String) -> Value
    ) throws -> Value {
        let path = file.path
        met.insert(path)
        if let fingerprint = gate.fingerprint(of: file, within: folder),
           let value = memory.value(at: path, fingerprint: fingerprint, as: Value.self) {
            return value
        }
        let read = try gate.readWithFingerprint(file, within: folder)
        let value = parse(read.text)
        memory.remember(value, at: path, fingerprint: read.fingerprint)
        return value
    }

    private func entries(of folder: URL) -> [String] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        return names.filter { LabName($0) != nil }.sorted()
    }

    private func readBlock(_ file: URL, _ refused: inout [String: SnapshotFileRefusal], _ met: inout Set<String>) -> KeyValueBlock? {
        do {
            return try remembered(file, within: folder, &met) { parser.blocks(in: $0).first }
        } catch let refusal as SnapshotFileRefusal {
            if refusal != .missing { refused[String(file.path.dropFirst(folder.path.count + 1))] = refusal }
            return nil
        } catch {
            return nil
        }
    }

    /// Reads `permanent=` from the lane's `.lab/meta` and the date of its `.lab/waits-for`,
    /// only when they sit in the lane's own folder under the project's root. The paths are built
    /// and compared on text: a file URL made from a path without saying whether it is a folder
    /// asks the disk, several times per lane on every read (lot-03 repos-processeur).
    private func enrich(_ lane: inout LaneRecord, root: String, _ met: inout Set<String>) {
        guard root.hasPrefix("/") else { return }
        let labPath = SnapshotFileGate.lexical(root + "/.worktrees/" + lane.lane + "/.lab")
        let labFolder = URL(fileURLWithPath: labPath, isDirectory: true)
        if let meta = lane.metaPath, meta.hasPrefix("/"), SnapshotFileGate.lexical(meta) == labPath + "/meta",
           let permanent = try? remembered(URL(fileURLWithPath: meta, isDirectory: false), within: labFolder, &met, parse: {
               $0.split(separator: "\n").contains("permanent=yes")
           }) {
            lane.permanent = permanent
        }
        if let waits = lane.waitsForPath, waits.hasPrefix("/"), SnapshotFileGate.lexical(waits) == labPath + "/waits-for" {
            lane.waitingSince = waitingDate(URL(fileURLWithPath: waits, isDirectory: false), within: labFolder, &met)
        }
    }

    /// The date of a lane's `.lab/waits-for`, remembered like a read file.
    private func waitingDate(_ file: URL, within folder: URL, _ met: inout Set<String>) -> Date? {
        let path = file.path
        met.insert(path)
        if let fingerprint = gate.fingerprint(of: file, within: folder),
           let date = memory.value(at: path, fingerprint: fingerprint, as: Date.self) {
            return date
        }
        guard let checked = gate.modificationDateWithFingerprint(of: file, within: folder) else { return nil }
        memory.remember(checked.date, at: path, fingerprint: checked.fingerprint)
        return checked.date
    }
}
