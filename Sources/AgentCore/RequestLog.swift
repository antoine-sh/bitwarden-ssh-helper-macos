import Foundation

public struct LogEntry: Equatable, Sendable {
    public var date: Date
    public var app: String
    public var key: String
    public var target: String
    public var decision: Decision

    public init(date: Date, app: String, key: String, target: String, decision: Decision) {
        self.date = date
        self.app = app
        self.key = key
        self.target = target
        self.decision = decision
    }
}

/// In-memory log of recent requests, newest first, trimmed to `capacity`.
public final class RequestLog: @unchecked Sendable {
    private let lock = NSLock()
    private let capacity: Int
    private var _entries: [LogEntry] = []

    public init(capacity: Int = 20) {
        self.capacity = capacity
    }

    public func append(_ entry: LogEntry) {
        lock.lock(); defer { lock.unlock() }
        _entries.insert(entry, at: 0)
        if _entries.count > capacity { _entries.removeLast(_entries.count - capacity) }
    }

    public var entries: [LogEntry] {
        lock.lock(); defer { lock.unlock() }
        return _entries
    }
}
