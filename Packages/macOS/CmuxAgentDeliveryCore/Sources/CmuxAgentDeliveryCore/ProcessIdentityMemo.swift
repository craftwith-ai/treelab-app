import os

/// What one process read returned: worth keeping for that process, or valid for this census only.
public enum ProcessIdentityMemoRead<Value: Sendable>: Sendable {
    /// A complete read of a process that is still the identified one: kept until the process goes.
    case lasting(Value)
    /// A read that raced an exit, a PID reuse or a failed system call: used once, read again next time.
    case transient(Value)
}

/// Remembers one read per exact process identity so an unchanged process is not read again.
///
/// The key carries the PID and its birth time, so a reused PID is another key. The executable
/// path is checked on every lookup: `exec` keeps PID and birth time but replaces the image,
/// and a changed path means the remembered value is stale. An unknown path is never trusted,
/// and a transient read is never kept. ``retain(only:)`` bounds the memory to live processes.
public final class ProcessIdentityMemo<Key: Hashable & Sendable, Value: Sendable>: Sendable {
    private struct Entry: Sendable {
        let executablePath: String
        let value: Value
    }

    private struct State: Sendable {
        var entries: [Key: Entry] = [:]
        var readCount = 0
    }

    private let state = OSAllocatedUnfairLock(initialState: State())

    public init() {}

    /// Returns the remembered value for an unchanged process, otherwise reads it once.
    ///
    /// `read` runs outside the lock, so concurrent censuses never wait on each other's system calls.
    public func value(
        for key: Key,
        executablePath: String?,
        read: () -> ProcessIdentityMemoRead<Value>
    ) -> Value {
        if let executablePath,
           let remembered = state.withLock({ $0.entries[key] }),
           remembered.executablePath == executablePath {
            return remembered.value
        }
        let result = read()
        state.withLock { state in
            state.readCount += 1
            switch result {
            case .lasting(let value):
                if let executablePath {
                    state.entries[key] = Entry(executablePath: executablePath, value: value)
                } else {
                    state.entries.removeValue(forKey: key)
                }
            case .transient:
                state.entries.removeValue(forKey: key)
            }
        }
        switch result {
        case .lasting(let value), .transient(let value):
            return value
        }
    }

    /// Stub (red step): only a path image is remembered, as before.
    public func value(for key: Key, image: ProcessImage?, read: () -> ProcessIdentityMemoRead<Value>) -> Value {
        if case .path(let path) = image { return value(for: key, executablePath: path, read: read) }
        return value(for: key, executablePath: nil, read: read)
    }

    /// Forgets every process that is not in the live set (exited processes, reused PIDs).
    public func retain(only liveKeys: Set<Key>) {
        state.withLock { state in
            state.entries = state.entries.filter { liveKeys.contains($0.key) }
        }
    }

    /// How many reads reached a process since creation: the work the memory could not avoid.
    public var readCount: Int { state.withLock { $0.readCount } }

    /// How many processes are remembered.
    public var count: Int { state.withLock { $0.entries.count } }
}
