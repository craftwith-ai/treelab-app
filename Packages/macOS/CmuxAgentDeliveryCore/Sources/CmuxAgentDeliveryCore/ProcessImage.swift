public import Foundation

/// Stub (red step): names an image by its path only, as the memory did before.
public enum ProcessImage: Hashable, Sendable {
    case path(String)
    case executableUUID(UUID)

    public static func current(pid: Int32, path: String?) -> ProcessImage? { path.map(ProcessImage.path) }
    public static func executableUUID(of pid: Int32) -> UUID? { nil }
}
