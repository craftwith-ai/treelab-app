import os

/// What one process read returned: worth keeping for that process, or valid for this census only.
public enum ProcessIdentityMemoRead<Value: Sendable>: Sendable {
    case lasting(Value)
    case transient(Value)
}

/// Stub: no memory yet (red step).
public final class ProcessIdentityMemo<Key: Hashable & Sendable, Value: Sendable>: Sendable {
    public init() {}
    public func value(for key: Key, executablePath: String?, read: () -> ProcessIdentityMemoRead<Value>) -> Value {
        switch read() {
        case .lasting(let value), .transient(let value): return value
        }
    }
    public func retain(only liveKeys: Set<Key>) {}
    public var readCount: Int { 0 }
    public var count: Int { 0 }
}
