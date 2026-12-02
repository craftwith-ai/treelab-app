import Darwin
import Foundation

/// What `lstat`/`fstat` say of one file: device, inode, size, owner, mode, and modification and
/// change dates to the nanosecond.
struct SnapshotFileFingerprint: Equatable, Sendable {
    let device: dev_t
    let inode: ino_t
    let size: off_t
    let owner: uid_t
    let mode: mode_t
    let modifiedSeconds: Int
    let modifiedNanoseconds: Int
    let changedSeconds: Int
    let changedNanoseconds: Int

    init(_ info: stat) {
        device = info.st_dev
        inode = info.st_ino
        size = info.st_size
        owner = info.st_uid
        mode = info.st_mode
        modifiedSeconds = info.st_mtimespec.tv_sec
        modifiedNanoseconds = info.st_mtimespec.tv_nsec
        changedSeconds = info.st_ctimespec.tv_sec
        changedNanoseconds = info.st_ctimespec.tv_nsec
    }
}

/// The last accepted read of each snapshot file, with the fingerprint of the file read.
///
/// lab rewrites one file at a time and each rewrite wakes a read of the whole folder: a file whose
/// fingerprint has not moved since its accepted read is taken from here, neither reopened nor
/// parsed again (lot-03 repos-processeur). Only accepted reads are kept, so a refusal is checked
/// again every time; a pass forgets the files it no longer met, so the memory follows the folder.
final class SnapshotReadMemory: @unchecked Sendable {
    private struct Entry {
        let fingerprint: SnapshotFileFingerprint
        let value: any Sendable
    }

    private let lock = NSLock()
    private var entries: [String: Entry] = [:]

    /// The value remembered for `path` when its file still has `fingerprint`.
    func value<Value: Sendable>(at path: String, fingerprint: SnapshotFileFingerprint, as type: Value.Type = Value.self) -> Value? {
        lock.withLock {
            guard let entry = entries[path], entry.fingerprint == fingerprint else { return nil }
            return entry.value as? Value
        }
    }

    /// Remembers what an accepted read of `path` gave.
    func remember(_ value: some Sendable, at path: String, fingerprint: SnapshotFileFingerprint) {
        lock.withLock { entries[path] = Entry(fingerprint: fingerprint, value: value) }
    }

    /// Forgets every file a whole pass did not meet.
    func keep(only paths: Set<String>) {
        lock.withLock { entries = entries.filter { paths.contains($0.key) } }
    }

    /// The remembered files.
    var paths: Set<String> { lock.withLock { Set(entries.keys) } }
}
