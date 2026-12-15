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
            if Task.isCancelled { return false }
        }
        return answer
    }
}
