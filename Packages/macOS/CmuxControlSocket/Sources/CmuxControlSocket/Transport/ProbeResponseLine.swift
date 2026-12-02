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
        bytes.append(contentsOf: block)
        guard let newline = bytes.firstIndex(of: 0x0A) else {
            searchedByteCount += bytes.count
            return nil
        }
        searchedByteCount += newline - bytes.startIndex + 1
        bytes = bytes[..<newline]
        return bytes
    }
}
