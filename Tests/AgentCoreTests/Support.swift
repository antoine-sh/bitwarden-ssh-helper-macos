import Foundation
@testable import AgentCore

/// Scripted `Approver` for tests. Answers come from `answers` in order; the last one repeats.
/// With a `delay`, it sleeps first and returns `false` if its task is cancelled meanwhile.
actor StubApprover: Approver {
    private let answers: [Bool]
    private let delay: Duration?
    private(set) var callCount = 0
    private(set) var reasons: [String] = []

    init(answers: [Bool] = [true], delay: Duration? = nil) {
        self.answers = answers
        self.delay = delay
    }

    func approve(_ context: SignContext, reason: String) async -> Bool {
        let answer = answers[min(callCount, answers.count - 1)]
        callCount += 1
        reasons.append(reason)
        if let delay {
            try? await Task.sleep(for: delay)
        }
        if Task.isCancelled { return false }
        return answer
    }
}

struct PipeClosed: Error {}

/// In-memory `MessageChannel` pair: frames sent on one end are received on the other.
/// `close()` ends both directions, so the peer's `receive()` returns nil.
/// Only one `receive()` may be outstanding at a time.
final class PipeChannel: MessageChannel, @unchecked Sendable {
    private var iterator: AsyncStream<AgentFrame>.Iterator
    private let inbox: AsyncStream<AgentFrame>.Continuation
    private let peerInbox: AsyncStream<AgentFrame>.Continuation

    private init(_ stream: AsyncStream<AgentFrame>, inbox: AsyncStream<AgentFrame>.Continuation,
                 peerInbox: AsyncStream<AgentFrame>.Continuation) {
        iterator = stream.makeAsyncIterator()
        self.inbox = inbox
        self.peerInbox = peerInbox
    }

    static func pair() -> (PipeChannel, PipeChannel) {
        let (a, aInbox) = AsyncStream<AgentFrame>.makeStream()
        let (b, bInbox) = AsyncStream<AgentFrame>.makeStream()
        return (PipeChannel(a, inbox: aInbox, peerInbox: bInbox),
                PipeChannel(b, inbox: bInbox, peerInbox: aInbox))
    }

    func receive() async -> AgentFrame? {
        await iterator.next()
    }

    func send(_ frame: AgentFrame) async throws {
        if case .terminated = peerInbox.yield(frame) { throw PipeClosed() }
    }

    func close() {
        inbox.finish()
        peerInbox.finish()
    }
}
