import XCTest
@testable import AgentCore

/// Upstream agent stand-in: answers type 11 with `identities`, type 13 with a signature,
/// anything else with SUCCESS. Records every frame it was sent.
final class FakeUpstream: MessageChannel, @unchecked Sendable {
    private let lock = NSLock()
    private let identities: AgentFrame
    private var replies: [AgentFrame] = []
    private var _sent: [AgentFrame] = []

    init(identities: AgentFrame) {
        self.identities = identities
    }

    var sent: [AgentFrame] {
        lock.lock(); defer { lock.unlock() }
        return _sent
    }

    func send(_ frame: AgentFrame) async throws {
        let reply: AgentFrame
        switch frame.type {
        case AgentMessageType.requestIdentities: reply = identities
        case AgentMessageType.signRequest: reply = AgentFrame(type: 14, payload: Data("sig".utf8))
        default: reply = AgentFrame(type: AgentMessageType.success, payload: Data())
        }
        lock.withLock {
            _sent.append(frame)
            replies.append(reply)
        }
    }

    func receive() async throws -> AgentFrame? {
        lock.withLock { replies.isEmpty ? nil : replies.removeFirst() }
    }

    func close() {}
}

/// Collects the environment callbacks.
final class Recorder: @unchecked Sendable {
    private let lock = NSLock()
    private var _decisions: [Decision] = []
    private var _upstream: [Bool] = []

    var decisions: [Decision] { lock.lock(); defer { lock.unlock() }; return _decisions }
    var upstream: [Bool] { lock.lock(); defer { lock.unlock() }; return _upstream }

    func decided(_ decision: Decision) { lock.lock(); defer { lock.unlock() }; _decisions.append(decision) }
    func upstream(_ available: Bool) { lock.lock(); defer { lock.unlock() }; _upstream.append(available) }
}

struct UpstreamDown: Error {}

final class ProxySessionTests: XCTestCase {
    let keyBlob = Data([7, 7, 7])
    let requester = Requester(originatingApp: "Terminal", chain: ["Terminal", "ssh"])

    var identitiesAnswer: AgentFrame {
        var w = SSHWriter()
        w.writeUInt32(1)
        w.writeString(keyBlob)
        w.writeString(Data("GitHub".utf8))
        return AgentFrame(type: AgentMessageType.identitiesAnswer, payload: w.data)
    }

    var signRequest: AgentFrame {
        var w = SSHWriter()
        w.writeString(keyBlob)
        w.writeString(Data("session data".utf8))
        w.writeUInt32(0)
        return AgentFrame(type: AgentMessageType.signRequest, payload: w.data)
    }

    let listRequest = AgentFrame(type: AgentMessageType.requestIdentities, payload: Data())

    func makeEnv(approver: StubApprover, upstream: FakeUpstream?, recorder: Recorder,
                 timeout: Duration = .seconds(60)) -> ProxyEnvironment {
        let queue = ApprovalQueue(cache: ApprovalCache(duration: 0), approver: approver, timeout: timeout)
        return ProxyEnvironment(
            queue: queue,
            keyNames: KeyNameStore(),
            describeHost: { _ in "github.com" },
            fingerprint: { _ in "SHA256:abc" },
            openUpstream: {
                guard let upstream else { throw UpstreamDown() }
                return upstream
            },
            onDecision: { _, decision in recorder.decided(decision) },
            onUpstream: { recorder.upstream($0) })
    }

    /// Starts a session and returns the client end of its channel plus the session task.
    func start(_ env: ProxyEnvironment) -> (PipeChannel, Task<Void, Never>) {
        let (client, proxySide) = PipeChannel.pair()
        let requester = self.requester
        let session = Task { await runProxySession(client: proxySide, requester: requester, env: env) }
        return (client, session)
    }

    func testListIsForwardedWithoutPrompt() async throws {
        let approver = StubApprover()
        let upstream = FakeUpstream(identities: identitiesAnswer)
        let recorder = Recorder()
        let (client, session) = start(makeEnv(approver: approver, upstream: upstream, recorder: recorder))

        try await client.send(listRequest)
        let reply = await client.receive()
        client.close()
        await session.value

        XCTAssertEqual(reply, identitiesAnswer)
        let calls = await approver.callCount
        XCTAssertEqual(calls, 0)
        XCTAssertEqual(recorder.upstream, [true])
    }

    func testApprovedSignIsForwarded() async throws {
        let approver = StubApprover(answers: [true])
        let upstream = FakeUpstream(identities: identitiesAnswer)
        let recorder = Recorder()
        let (client, session) = start(makeEnv(approver: approver, upstream: upstream, recorder: recorder))

        try await client.send(signRequest)
        let reply = await client.receive()
        client.close()
        await session.value

        XCTAssertEqual(reply, AgentFrame(type: 14, payload: Data("sig".utf8)))
        XCTAssertEqual(recorder.decisions, [.approved])
        XCTAssertEqual(upstream.sent, [signRequest])
    }

    func testDeniedSignNeverReachesUpstream() async throws {
        let approver = StubApprover(answers: [false])
        let upstream = FakeUpstream(identities: identitiesAnswer)
        let recorder = Recorder()
        let (client, session) = start(makeEnv(approver: approver, upstream: upstream, recorder: recorder))

        try await client.send(signRequest)
        let reply = await client.receive()
        client.close()
        await session.value

        XCTAssertEqual(reply, .failure)
        XCTAssertEqual(recorder.decisions, [.denied])
        XCTAssertFalse(upstream.sent.contains { $0.type == AgentMessageType.signRequest })
    }

    func bindFrame(_ payload: Data) -> AgentFrame {
        AgentFrame(type: AgentMessageType.extension_, payload: payload)
    }

    func testSecondAuthBindRefusedAndNotForwarded() async throws {
        let upstream = FakeUpstream(identities: identitiesAnswer)
        let (client, session) = start(makeEnv(approver: StubApprover(), upstream: upstream, recorder: Recorder()))

        try await client.send(bindFrame(Captured.ed25519Bind))
        let first = await client.receive()
        try await client.send(bindFrame(Captured.ecdsa256Bind))
        let second = await client.receive()
        client.close()
        await session.value

        XCTAssertEqual(first?.type, AgentMessageType.success)
        XCTAssertEqual(second, .failure)
        XCTAssertEqual(upstream.sent, [bindFrame(Captured.ed25519Bind)])
    }

    func signFrame(_ data: Data) -> AgentFrame {
        var w = SSHWriter()
        w.writeString(Captured.userKey)
        w.writeString(data)
        w.writeUInt32(0)
        return AgentFrame(type: AgentMessageType.signRequest, payload: w.data)
    }

    func testForgedBindNotForwardedAndItsHostNotShown() async throws {
        let approver = StubApprover(answers: [true])
        let upstream = FakeUpstream(identities: identitiesAnswer)
        let (client, session) = start(makeEnv(approver: approver, upstream: upstream, recorder: Recorder()))
        var forged = Captured.ed25519Bind
        forged[forged.endIndex - 2] ^= 1 // inside the signature

        try await client.send(bindFrame(forged))
        let bindReply = await client.receive()
        try await client.send(signFrame(Captured.ed25519Userauth))
        _ = await client.receive()
        client.close()
        await session.value

        XCTAssertEqual(bindReply, .failure)
        let reasons = await approver.reasons
        XCTAssertEqual(reasons, ["approve Terminal → ssh using 'SHA256:abc' for an unknown host"])
        XCTAssertFalse(upstream.sent.contains(bindFrame(forged)))
    }

    func testSignForAnotherSessionRefusedWithoutPrompt() async throws {
        let approver = StubApprover(answers: [true])
        let upstream = FakeUpstream(identities: identitiesAnswer)
        let (client, session) = start(makeEnv(approver: approver, upstream: upstream, recorder: Recorder()))

        try await client.send(bindFrame(Captured.ed25519Bind))
        _ = await client.receive()
        try await client.send(signFrame(Captured.ecdsa256Userauth))
        let reply = await client.receive()
        client.close()
        await session.value

        XCTAssertEqual(reply, .failure)
        let calls = await approver.callCount
        XCTAssertEqual(calls, 0)
        XCTAssertFalse(upstream.sent.contains { $0.type == AgentMessageType.signRequest })
    }

    func testAddIdentityRefused() async throws {
        let approver = StubApprover()
        let upstream = FakeUpstream(identities: identitiesAnswer)
        let recorder = Recorder()
        let (client, session) = start(makeEnv(approver: approver, upstream: upstream, recorder: recorder))

        try await client.send(AgentFrame(type: 17, payload: Data([1, 2, 3])))
        let reply = await client.receive()
        client.close()
        await session.value

        XCTAssertEqual(reply, .failure)
        XCTAssertEqual(upstream.sent, [])
    }

    func testMalformedFrameRefused() async throws {
        let approver = StubApprover()
        let upstream = FakeUpstream(identities: identitiesAnswer)
        let recorder = Recorder()
        let (client, session) = start(makeEnv(approver: approver, upstream: upstream, recorder: recorder))

        try await client.send(AgentFrame(type: AgentMessageType.signRequest, payload: Data()))
        let reply = await client.receive()
        client.close()
        await session.value

        XCTAssertEqual(reply, .failure)
        XCTAssertEqual(upstream.sent, [])
        let calls = await approver.callCount
        XCTAssertEqual(calls, 0)
    }

    func testUpstreamUnavailableRepliesFailure() async throws {
        let approver = StubApprover()
        let recorder = Recorder()
        let (client, session) = start(makeEnv(approver: approver, upstream: nil, recorder: recorder))

        try await client.send(listRequest)
        let first = await client.receive()
        try await client.send(listRequest)
        let second = await client.receive()
        client.close()
        await session.value

        XCTAssertEqual(first, .failure)
        XCTAssertEqual(second, .failure)
        // Each frame retries the upstream.
        XCTAssertEqual(recorder.upstream, [false, false])
    }

    func testClientEOFWhilePromptPendingEndsSession() async throws {
        let approver = StubApprover(answers: [true], delay: .seconds(5))
        let upstream = FakeUpstream(identities: identitiesAnswer)
        let recorder = Recorder()
        let (client, session) = start(makeEnv(approver: approver, upstream: upstream, recorder: recorder,
                                              timeout: .seconds(5)))

        try await client.send(signRequest)
        while await approver.callCount == 0 { try await Task.sleep(for: .milliseconds(5)) }
        let closedAt = ContinuousClock.now
        client.close()
        await session.value
        let elapsed = ContinuousClock.now - closedAt

        XCTAssertLessThan(elapsed, .seconds(1))
        XCTAssertEqual(recorder.decisions, [.denied])
        XCTAssertEqual(upstream.sent, [])
    }

    func testFrameSentWhilePromptPendingIsProcessedAfterIt() async throws {
        let approver = StubApprover(answers: [true], delay: .milliseconds(100))
        let upstream = FakeUpstream(identities: identitiesAnswer)
        let recorder = Recorder()
        let (client, session) = start(makeEnv(approver: approver, upstream: upstream, recorder: recorder))

        try await client.send(signRequest)
        try await client.send(listRequest)
        let first = await client.receive()
        let second = await client.receive()
        client.close()
        await session.value

        XCTAssertEqual(first?.type, AgentMessageType.signResponse)
        XCTAssertEqual(second, identitiesAnswer)
        XCTAssertEqual(recorder.decisions, [.approved])
        XCTAssertEqual(upstream.sent, [signRequest, listRequest])
    }

    func testKeyNameFromListUsedInPrompt() async throws {
        let approver = StubApprover(answers: [true])
        let upstream = FakeUpstream(identities: identitiesAnswer)
        let recorder = Recorder()
        let (client, session) = start(makeEnv(approver: approver, upstream: upstream, recorder: recorder))

        try await client.send(listRequest)
        _ = await client.receive()
        try await client.send(signRequest)
        _ = await client.receive()
        client.close()
        await session.value

        let reasons = await approver.reasons
        XCTAssertEqual(reasons.count, 1)
        XCTAssertTrue(reasons[0].contains("'GitHub'"), reasons[0])
    }
}
