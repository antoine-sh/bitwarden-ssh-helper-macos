import Foundation

public protocol Approver: Sendable {
    /// Implementations must return `false` promptly when their task is cancelled.
    func approve(_ context: SignContext, reason: String) async -> Bool
}

public enum Decision: Equatable, Sendable {
    case approved, remembered, denied
    /// A git fetch, signed without a prompt and not remembered.
    case fetch
}

/// Runs approval prompts strictly one at a time, in arrival order, with a timeout.
public actor ApprovalQueue {
    private let cache: ApprovalCache
    private let approver: Approver
    private let timeout: Duration
    private let allowsGitFetch: @Sendable () -> Bool
    /// Completes when the most recently queued request has finished its turn.
    private var tail: Task<Void, Never>?
    public private(set) var pendingCount = 0

    /// `allowsGitFetch` is read for every request: when it returns true, a git fetch
    /// to a known host that is not forwarded is approved without a prompt.
    public init(cache: ApprovalCache, approver: Approver, timeout: Duration = .seconds(60),
                allowsGitFetch: @escaping @Sendable () -> Bool = { false }) {
        self.cache = cache
        self.approver = approver
        self.timeout = timeout
        self.allowsGitFetch = allowsGitFetch
    }

    public func decide(_ context: SignContext) async -> Decision {
        if context.requester.isGitFetch, context.forwardedFrom == nil,
           case .host = context.target, allowsGitFetch() {
            return .fetch
        }
        let key = ApprovalKey(context)
        // Unverified origins all share one name, so one approval would cover any host.
        let remembers = context.forwardedFrom != unknownOrigin
        if remembers && cache.isApproved(key) { return .remembered }

        pendingCount += 1
        defer { pendingCount -= 1 }
        let previous = tail
        let (turnDone, finishTurn) = AsyncStream<Void>.makeStream()
        tail = Task { for await _ in turnDone {} }
        defer { finishTurn.finish() }
        await previous?.value

        // A caller that went away while waiting gets no prompt and no cached answer.
        if Task.isCancelled { return .denied }
        // An approval granted while this request waited covers it.
        if remembers && cache.isApproved(key) { return .remembered }
        let approved = await prompt(context)
        if approved && remembers && !Task.isCancelled { cache.remember(key) }
        return approved ? .approved : .denied
    }

    private func prompt(_ context: SignContext) async -> Bool {
        let approver = self.approver
        let timeout = self.timeout
        return await withTaskGroup(of: Bool.self) { group in
            group.addTask { await approver.approve(context, reason: promptReason(context)) }
            group.addTask {
                try? await Task.sleep(for: timeout)
                return false
            }
            let result = await group.next() ?? false
            group.cancelAll()
            return result
        }
    }
}
