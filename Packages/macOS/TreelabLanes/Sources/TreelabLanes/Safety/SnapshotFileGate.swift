public import Foundation

/// Reads a file only when it is safe to trust: inside its folder, not a link, a regular file,
/// owned by the user, writable by nobody else, and small.
///
/// The file is opened with `O_NOFOLLOW` and checked on the open descriptor (`fstat`), so it
/// cannot be swapped between the check and the read.
public struct SnapshotFileGate: Sendable {
    /// The owner every file and folder must have, the current user by default.
    public let ownerID: uid_t
    /// The largest file read, 256 KiB by default (lab's files are a few kilobytes).
    public let maxBytes: Int
    /// Told the path of each file the gate is about to open (test seam; `nil` in the app).
    let openObserver: (@Sendable (String) -> Void)?

    /// Creates a gate.
    /// - Parameters:
    ///   - ownerID: the expected owner, `geteuid()` by default; tests pass another one.
    ///   - maxBytes: the size ceiling.
    public init(ownerID: uid_t = geteuid(), maxBytes: Int = 256 * 1024) {
        self.init(ownerID: ownerID, maxBytes: maxBytes, openObserver: nil)
    }

    /// Creates a gate that tells `openObserver` each file it is about to open (tests count opens).
    /// - Parameters:
    ///   - ownerID: the expected owner.
    ///   - maxBytes: the size ceiling.
    ///   - openObserver: called with the file's path before each open.
    init(ownerID: uid_t = geteuid(), maxBytes: Int = 256 * 1024, openObserver: (@Sendable (String) -> Void)?) {
        self.ownerID = ownerID
        self.maxBytes = maxBytes
        self.openObserver = openObserver
    }

    /// Reads `file` after the checks.
    /// - Parameters:
    ///   - file: the file to read.
    ///   - folder: the folder it must stay inside; the folder itself must be the user's and not writable by others.
    /// - Returns: the content as UTF-8 text (invalid bytes replaced).
    /// - Throws: ``SnapshotFileRefusal`` naming the first failed check.
    public func read(_ file: URL, within folder: URL) throws -> String {
        try readWithFingerprint(file, within: folder).text
    }

    /// Reads `file` after the checks, with the fingerprint of the very file read (taken on the
    /// open descriptor before the read: a write during the read makes the next ``fingerprint(of:within:)``
    /// differ, so a remembered read is never newer than its fingerprint says).
    /// - Parameters:
    ///   - file: the file to read.
    ///   - folder: the folder it must stay inside.
    /// - Returns: the content and its fingerprint.
    /// - Throws: ``SnapshotFileRefusal`` naming the first failed check.
    func readWithFingerprint(_ file: URL, within folder: URL) throws -> (text: String, fingerprint: SnapshotFileFingerprint) {
        guard let filePath = Self.inside(file, folder) else { throw SnapshotFileRefusal.outsideFolder }
        try checkFolder(Self.lexical(folder.path))
        openObserver?(filePath)
        let descriptor = try Self.openInside(filePath, folder)
        defer { close(descriptor) }
        var info = stat()
        guard fstat(descriptor, &info) == 0 else { throw SnapshotFileRefusal.unreadable }
        guard (info.st_mode & S_IFMT) == S_IFREG else { throw SnapshotFileRefusal.notRegularFile }
        guard info.st_uid == ownerID else { throw SnapshotFileRefusal.wrongOwner }
        guard (info.st_mode & (S_IWGRP | S_IWOTH)) == 0 else { throw SnapshotFileRefusal.writableByOthers }
        guard info.st_size <= off_t(maxBytes) else { throw SnapshotFileRefusal.tooLarge }
        var data = Data(count: Int(info.st_size))
        let count = data.withUnsafeMutableBytes { buffer -> Int in
            guard let base = buffer.baseAddress else { return 0 }
            return Darwin.read(descriptor, base, buffer.count)
        }
        guard count >= 0 else { throw SnapshotFileRefusal.unreadable }
        return (String(decoding: data.prefix(count), as: UTF8.self), SnapshotFileFingerprint(info))
    }

    /// The modification date of `file` when it passes the same checks, without reading it.
    /// - Parameters:
    ///   - file: the file.
    ///   - folder: the folder it must stay inside.
    /// - Returns: its modification date, or `nil` when it is refused or missing.
    public func modificationDate(of file: URL, within folder: URL) -> Date? {
        modificationDateWithFingerprint(of: file, within: folder)?.date
    }

    /// ``modificationDate(of:within:)`` with the fingerprint of the file checked.
    func modificationDateWithFingerprint(of file: URL, within folder: URL) -> (date: Date, fingerprint: SnapshotFileFingerprint)? {
        guard let filePath = Self.inside(file, folder) else { return nil }
        openObserver?(filePath)
        guard let descriptor = try? Self.openInside(filePath, folder) else { return nil }
        defer { close(descriptor) }
        var info = stat()
        guard fstat(descriptor, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG,
              info.st_uid == ownerID, (info.st_mode & (S_IWGRP | S_IWOTH)) == 0 else { return nil }
        return (Date(timeIntervalSince1970: TimeInterval(info.st_mtimespec.tv_sec)), SnapshotFileFingerprint(info))
    }

    /// The fingerprint of `file` as it stands now, without opening it: `nil` when it is outside
    /// `folder`, missing, not a regular file (a link is not followed), or when `folder` fails its
    /// checks. Equal to the fingerprint of an earlier accepted read, it proves the same file,
    /// unchanged since: same device and inode (a link or another file put in its place differs),
    /// same size, owner, mode and modification and change dates (any write, `chmod`, `chown` or
    /// new link moves the change date).
    func fingerprint(of file: URL, within folder: URL) -> SnapshotFileFingerprint? {
        guard let filePath = Self.inside(file, folder), (try? checkFolder(Self.lexical(folder.path))) != nil else { return nil }
        var info = stat()
        guard lstat(filePath, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG else { return nil }
        return SnapshotFileFingerprint(info)
    }

    /// The file's path when it stays inside `folder`, compared on text alone (`.` and `..`
    /// resolved without the disk: Foundation's standardizing drops `/private` only for paths
    /// that exist, which would make a missing file look outside its folder).
    /// Opens the file without following a link at its end, then checks where it really is: a
    /// folder on the way that is a link leading out of `folder` is refused (`outsideFolder`).
    private static func openInside(_ filePath: String, _ folder: URL) throws -> Int32 {
        let descriptor = open(filePath, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard descriptor >= 0 else {
            switch errno {
            case ELOOP: throw SnapshotFileRefusal.symbolicLink
            case ENOENT, ENOTDIR: throw SnapshotFileRefusal.missing
            default: throw SnapshotFileRefusal.unreadable
            }
        }
        var opened = [CChar](repeating: 0, count: Int(MAXPATHLEN))
        guard let realFolder = realpath(folder.path, nil) else {
            close(descriptor)
            throw SnapshotFileRefusal.missing
        }
        let folderPath = String(cString: realFolder)
        free(realFolder)
        guard fcntl(descriptor, F_GETPATH, &opened) == 0 else {
            close(descriptor)
            throw SnapshotFileRefusal.unreadable
        }
        let prefix = folderPath.hasSuffix("/") ? folderPath : folderPath + "/"
        let openedPath = String(decoding: opened.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
        guard openedPath.hasPrefix(prefix) else {
            close(descriptor)
            throw SnapshotFileRefusal.outsideFolder
        }
        return descriptor
    }

    private static func inside(_ file: URL, _ folder: URL) -> String? {
        let folderPath = lexical(folder.path)
        let filePath = lexical(file.path)
        let prefix = folderPath.hasSuffix("/") ? folderPath : folderPath + "/"
        return filePath.hasPrefix(prefix) && filePath.utf8.count > prefix.utf8.count ? filePath : nil
    }

    /// `path` absolute, with `.` and `..` resolved on text alone and no empty component.
    static func lexical(_ path: String) -> String {
        // Every read of the folder checks each file's path: one already in that form is returned
        // as it is, without splitting and joining it again (lot-03 repos-processeur).
        if isLexical(path) { return path }
        var parts: [Substring] = []
        for part in path.split(separator: "/") {
            if part == "." { continue }
            if part == ".." { _ = parts.popLast(); continue }
            parts.append(part)
        }
        return "/" + parts.joined(separator: "/")
    }

    /// Whether ``lexical(_:)`` would give `path` back unchanged: it starts with `/`, does not end
    /// with one, and no component is empty, `.` or `..`.
    static func isLexical(_ path: String) -> Bool {
        let slash = UInt8(ascii: "/"), dot = UInt8(ascii: ".")
        var bytes = path.utf8.makeIterator()
        guard bytes.next() == slash else { return false }
        var length = 0
        var onlyDots = true
        while let byte = bytes.next() {
            if byte == slash {
                if length == 0 || (onlyDots && length <= 2) { return false }
                length = 0
                onlyDots = true
            } else {
                length += 1
                if byte != dot { onlyDots = false }
            }
        }
        return length > 0 && !(onlyDots && length <= 2)
    }

    private func checkFolder(_ path: String) throws {
        var info = stat()
        guard stat(path, &info) == 0 else { throw SnapshotFileRefusal.missing }
        guard (info.st_mode & S_IFMT) == S_IFDIR else { throw SnapshotFileRefusal.notRegularFile }
        guard info.st_uid == ownerID else { throw SnapshotFileRefusal.wrongOwner }
        guard (info.st_mode & (S_IWGRP | S_IWOTH)) == 0 else { throw SnapshotFileRefusal.writableByOthers }
    }
}
