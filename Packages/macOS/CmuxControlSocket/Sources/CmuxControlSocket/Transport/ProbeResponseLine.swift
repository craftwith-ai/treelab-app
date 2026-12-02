internal import Foundation

/// The bytes of a probe response up to its first newline, gathered one read
/// block at a time.
///
/// A health check reads its daemon's whole reply this way every few seconds,
/// so the search for the newline must cost the length of the reply, not more
/// (lot-03 repos-processeur).
struct ProbeResponseLine {
    /// Every byte received so far, newline excluded once it has arrived.
    private(set) var bytes = Data()
    /// Bytes searched for the newline so far.
    private(set) var searchedByteCount = 0

    /// Adds one read block.
    ///
    /// - Parameter block: The bytes the last read returned.
    /// - Returns: The bytes before the first newline once it has arrived,
    ///   otherwise nil.
    mutating func append(_ block: ArraySlice<UInt8>) -> Data? {
        // A newline can only be in the block just read: the bytes gathered
        // before it were searched when they arrived.
        guard let newline = block.firstIndex(of: 0x0A) else {
            searchedByteCount += block.count
            bytes.append(contentsOf: block)
            return nil
        }
        searchedByteCount += newline - block.startIndex + 1
        bytes.append(contentsOf: block[..<newline])
        return bytes
    }
}
