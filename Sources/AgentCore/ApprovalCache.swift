import Foundation

public struct ApprovalKey: Hashable, Sendable {
    public var keyBlob: Data
    public var target: Target
    public var originatingApp: String
    /// An approval for a forwarded request covers only requests forwarded from the same host.
    public var forwardedFrom: String?

    public init(_ c: SignContext) {
        keyBlob = c.keyBlob
        target = c.target
        originatingApp = c.requester.originatingApp
        forwardedFrom = c.forwardedFrom
    }
}

/// Timed approval memory. Each entry expires `duration` seconds after it was remembered,
/// using the duration in force at that moment.
public final class ApprovalCache: @unchecked Sendable {
    private let lock = NSLock()
    private let now: @Sendable () -> Date
    private var expiries: [ApprovalKey: Date] = [:]
    private var _duration: TimeInterval

    public init(duration: TimeInterval, now: @escaping @Sendable () -> Date = { Date() }) {
        _duration = duration
        self.now = now
    }

    public var duration: TimeInterval {
        get { lock.lock(); defer { lock.unlock() }; return _duration }
        set { lock.lock(); defer { lock.unlock() }; _duration = newValue }
    }

    public func isApproved(_ key: ApprovalKey) -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard let expiry = expiries[key] else { return false }
        return now() < expiry
    }

    public func remember(_ key: ApprovalKey) {
        lock.lock(); defer { lock.unlock() }
        guard _duration > 0 else { return }
        expiries[key] = now() + _duration
    }

    public func forgetAll() {
        lock.lock(); defer { lock.unlock() }
        expiries.removeAll()
    }
}
