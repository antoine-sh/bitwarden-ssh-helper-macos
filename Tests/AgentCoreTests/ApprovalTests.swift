import XCTest
@testable import AgentCore

final class TestClock: @unchecked Sendable {
    private let lock = NSLock()
    private var current = Date(timeIntervalSince1970: 1_000_000)

    var now: Date {
        lock.lock(); defer { lock.unlock() }
        return current
    }

    func advance(_ seconds: TimeInterval) {
        lock.lock(); defer { lock.unlock() }
        current += seconds
    }
}

final class ApprovalTests: XCTestCase {
    func context(app: String = "Terminal", forwardedFrom: String? = nil) -> SignContext {
        SignContext(keyBlob: Data([1, 2, 3]), keyLabel: "GitHub", target: .host("github.com"),
                    requester: Requester(originatingApp: app, chain: [app, "ssh"]),
                    forwardedFrom: forwardedFrom)
    }

    func testCacheExpiry() {
        let clock = TestClock()
        let cache = ApprovalCache(duration: 300, now: { clock.now })
        let key = ApprovalKey(context())
        cache.remember(key)
        clock.advance(299)
        XCTAssertTrue(cache.isApproved(key))
        clock.advance(2)
        XCTAssertFalse(cache.isApproved(key))
    }

    func testCacheUsesDurationInForceWhenRemembered() {
        let clock = TestClock()
        let cache = ApprovalCache(duration: 300, now: { clock.now })
        let key = ApprovalKey(context())
        cache.remember(key)
        cache.duration = 60
        clock.advance(299)
        XCTAssertTrue(cache.isApproved(key))
    }

    func testZeroDurationNeverRemembers() {
        let cache = ApprovalCache(duration: 0)
        let key = ApprovalKey(context())
        cache.remember(key)
        XCTAssertFalse(cache.isApproved(key))
    }

    func testForgetAll() {
        let cache = ApprovalCache(duration: 300)
        let key = ApprovalKey(context())
        cache.remember(key)
        cache.forgetAll()
        XCTAssertFalse(cache.isApproved(key))
    }

    func testApprovedThenRemembered() async {
        let approver = StubApprover(answers: [true])
        let queue = ApprovalQueue(cache: ApprovalCache(duration: 300), approver: approver)
        let first = await queue.decide(context())
        let second = await queue.decide(context())
        XCTAssertEqual(first, .approved)
        XCTAssertEqual(second, .remembered)
        let calls = await approver.callCount
        XCTAssertEqual(calls, 1)
        let reasons = await approver.reasons
        XCTAssertEqual(reasons, [promptReason(context())])
    }

    func testDifferentAppPromptsAgain() async {
        let approver = StubApprover(answers: [true])
        let queue = ApprovalQueue(cache: ApprovalCache(duration: 300), approver: approver)
        let terminal = await queue.decide(context(app: "Terminal"))
        let cursor = await queue.decide(context(app: "Cursor"))
        XCTAssertEqual(terminal, .approved)
        XCTAssertEqual(cursor, .approved)
        let calls = await approver.callCount
        XCTAssertEqual(calls, 2)
    }

    func testForwardedRememberedPerOrigin() async {
        let approver = StubApprover(answers: [true, true, true])
        let queue = ApprovalQueue(cache: ApprovalCache(duration: 300), approver: approver)
        let first = await queue.decide(context(forwardedFrom: "build.example.com"))
        let again = await queue.decide(context(forwardedFrom: "build.example.com"))
        let otherHost = await queue.decide(context(forwardedFrom: "other.example.com"))
        let local = await queue.decide(context())
        XCTAssertEqual([first, again, otherHost, local], [.approved, .remembered, .approved, .approved])
        let calls = await approver.callCount
        XCTAssertEqual(calls, 3)
    }

    func testForwardedFromUnknownOriginNeverRemembered() async {
        let approver = StubApprover(answers: [true])
        let queue = ApprovalQueue(cache: ApprovalCache(duration: 300), approver: approver)
        let ctx = context(forwardedFrom: unknownOrigin)
        let first = await queue.decide(ctx)
        let second = await queue.decide(ctx)
        XCTAssertEqual(first, .approved)
        XCTAssertEqual(second, .approved)
        let calls = await approver.callCount
        XCTAssertEqual(calls, 2)
    }

    func testDeniedNotRemembered() async {
        let approver = StubApprover(answers: [false])
        let queue = ApprovalQueue(cache: ApprovalCache(duration: 300), approver: approver)
        let first = await queue.decide(context())
        let second = await queue.decide(context())
        XCTAssertEqual(first, .denied)
        XCTAssertEqual(second, .denied)
        let calls = await approver.callCount
        XCTAssertEqual(calls, 2)
    }

    func testTimeoutDenies() async {
        let approver = StubApprover(answers: [true], delay: .seconds(30))
        let queue = ApprovalQueue(cache: ApprovalCache(duration: 300), approver: approver,
                                  timeout: .milliseconds(50))
        let start = ContinuousClock.now
        let decision = await queue.decide(context())
        XCTAssertEqual(decision, .denied)
        XCTAssertLessThan(ContinuousClock.now - start, .seconds(1))
    }

    func testConcurrentRequestsShareOnePrompt() async {
        let approver = StubApprover(answers: [true], delay: .milliseconds(50))
        let queue = ApprovalQueue(cache: ApprovalCache(duration: 300), approver: approver)
        async let a = queue.decide(context())
        async let b = queue.decide(context())
        let decisions = await [a, b]
        XCTAssertEqual(decisions.filter { $0 == .approved }.count, 1)
        XCTAssertEqual(decisions.filter { $0 == .remembered }.count, 1)
        let calls = await approver.callCount
        XCTAssertEqual(calls, 1)
    }

    func testQueuedRequestRechecksCacheAtItsTurn() async {
        let approver = StubApprover(answers: [true], delay: .milliseconds(50))
        let queue = ApprovalQueue(cache: ApprovalCache(duration: 0), approver: approver)
        async let a = queue.decide(context())
        async let b = queue.decide(context())
        let decisions = await [a, b]
        XCTAssertEqual(decisions, [.approved, .approved])
        let calls = await approver.callCount
        XCTAssertEqual(calls, 2)
    }

    func testPendingCountTracksWaitingAndPromptingAndReturnsToZero() async {
        let approver = StubApprover(answers: [true], delay: .milliseconds(100))
        let queue = ApprovalQueue(cache: ApprovalCache(duration: 0), approver: approver)
        let initial = await queue.pendingCount
        XCTAssertEqual(initial, 0)
        let a = Task { await queue.decide(context()) }
        let b = Task { await queue.decide(context()) }
        var peak = 0
        for _ in 0..<50 where peak < 2 {
            peak = max(peak, await queue.pendingCount)
            try? await Task.sleep(for: .milliseconds(2))
        }
        XCTAssertEqual(peak, 2)
        _ = await (a.value, b.value)
        let final = await queue.pendingCount
        XCTAssertEqual(final, 0)
    }

    func testCancelledWaiterIsNotRememberedWhenCacheFilledMeanwhile() async {
        let approver = StubApprover(answers: [true], delay: .milliseconds(100))
        let queue = ApprovalQueue(cache: ApprovalCache(duration: 300), approver: approver)
        let a = Task { await queue.decide(context(app: "Terminal")) }
        var prompting = 0
        for _ in 0..<50 where prompting < 1 {
            prompting = await approver.callCount
            try? await Task.sleep(for: .milliseconds(2))
        }
        let b = Task { await queue.decide(context(app: "Terminal")) }
        var pending = 0
        for _ in 0..<50 where pending < 2 {
            pending = await queue.pendingCount
            try? await Task.sleep(for: .milliseconds(2))
        }
        b.cancel()
        let (_, decisionB) = await (a.value, b.value)
        XCTAssertEqual(decisionB, .denied)
    }

    func testCancelledQueuedRequestIsDeniedWithoutPrompt() async {
        let approver = StubApprover(answers: [true], delay: .milliseconds(100))
        let queue = ApprovalQueue(cache: ApprovalCache(duration: 300), approver: approver)
        let a = Task { await queue.decide(context(app: "Terminal")) }
        var prompting = 0
        for _ in 0..<50 where prompting < 1 {
            prompting = await approver.callCount
            try? await Task.sleep(for: .milliseconds(2))
        }
        XCTAssertEqual(prompting, 1, "A must be prompting before B is queued")
        let b = Task { await queue.decide(context(app: "Cursor")) }
        var pending = 0
        for _ in 0..<50 where pending < 2 {
            pending = await queue.pendingCount
            try? await Task.sleep(for: .milliseconds(2))
        }
        XCTAssertEqual(pending, 2)
        b.cancel()
        let (decisionA, decisionB) = await (a.value, b.value)
        XCTAssertEqual(decisionA, .approved)
        XCTAssertEqual(decisionB, .denied)
        let calls = await approver.callCount
        XCTAssertEqual(calls, 1)
        let after = await queue.pendingCount
        XCTAssertEqual(after, 0)
        let c = await queue.decide(context(app: "iTerm2"))
        XCTAssertEqual(c, .approved)
    }

    func testRequestLogCapacity() {
        let log = RequestLog()
        for i in 0..<25 {
            log.append(LogEntry(date: Date(timeIntervalSince1970: TimeInterval(i)), app: "app\(i)",
                                key: "GitHub", target: "github.com", decision: .approved))
        }
        XCTAssertEqual(log.entries.count, 20)
        XCTAssertEqual(log.entries.first?.app, "app24")
        XCTAssertEqual(log.entries.last?.app, "app5")
    }

    func fetchContext(target: Target = .host("github.com"), forwardedFrom: String? = nil) -> SignContext {
        SignContext(keyBlob: Data([1, 2, 3]), keyLabel: "GitHub", target: target,
                    requester: Requester(originatingApp: "herdr", chain: ["herdr", "git", "ssh"], isGitFetch: true),
                    forwardedFrom: forwardedFrom)
    }

    func testFetchApprovedWithoutPrompt() async {
        let approver = StubApprover(answers: [true])
        let queue = ApprovalQueue(cache: ApprovalCache(duration: 300), approver: approver, allowsGitFetch: { true })
        let decision = await queue.decide(fetchContext())
        XCTAssertEqual(decision, .fetch)
        let calls = await approver.callCount
        XCTAssertEqual(calls, 0)
    }

    func testFetchNotRemembered() async {
        let approver = StubApprover(answers: [true])
        let queue = ApprovalQueue(cache: ApprovalCache(duration: 300), approver: approver, allowsGitFetch: { true })
        let fetch = await queue.decide(fetchContext())
        let push = await queue.decide(context(app: "herdr"))
        XCTAssertEqual(fetch, .fetch)
        XCTAssertEqual(push, .approved)
        let calls = await approver.callCount
        XCTAssertEqual(calls, 1)
    }

    func testFetchPromptsWhenDisabled() async {
        let approver = StubApprover(answers: [true])
        let queue = ApprovalQueue(cache: ApprovalCache(duration: 300), approver: approver)
        let decision = await queue.decide(fetchContext())
        XCTAssertEqual(decision, .approved)
        let calls = await approver.callCount
        XCTAssertEqual(calls, 1)
    }

    func testFetchToggleReadEachTime() async {
        final class Flag: @unchecked Sendable {
            private let lock = NSLock()
            private var value = true
            var get: Bool { lock.lock(); defer { lock.unlock() }; return value }
            func set(_ v: Bool) { lock.lock(); defer { lock.unlock() }; value = v }
        }
        let flag = Flag()
        let approver = StubApprover(answers: [true])
        let queue = ApprovalQueue(cache: ApprovalCache(duration: 0), approver: approver, allowsGitFetch: { flag.get })
        let first = await queue.decide(fetchContext())
        flag.set(false)
        let second = await queue.decide(fetchContext())
        XCTAssertEqual(first, .fetch)
        XCTAssertEqual(second, .approved)
    }

    func testFetchWithoutHostPrompts() async {
        let approver = StubApprover(answers: [true])
        let queue = ApprovalQueue(cache: ApprovalCache(duration: 300), approver: approver, allowsGitFetch: { true })
        let decision = await queue.decide(fetchContext(target: .unknownHost))
        XCTAssertEqual(decision, .approved)
        let calls = await approver.callCount
        XCTAssertEqual(calls, 1)
    }

    func testForwardedFetchPrompts() async {
        let approver = StubApprover(answers: [true])
        let queue = ApprovalQueue(cache: ApprovalCache(duration: 300), approver: approver, allowsGitFetch: { true })
        let decision = await queue.decide(fetchContext(forwardedFrom: "jump"))
        XCTAssertEqual(decision, .approved)
        let calls = await approver.callCount
        XCTAssertEqual(calls, 1)
    }
}
