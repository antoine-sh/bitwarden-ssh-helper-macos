import Foundation

/// A bidirectional stream of agent frames.
public protocol MessageChannel: Sendable {
    /// Returns nil at end of stream.
    func receive() async throws -> AgentFrame?
    func send(_ frame: AgentFrame) async throws
    func close()
}

public struct ProxyEnvironment: Sendable {
    public var queue: ApprovalQueue
    public var keyNames: KeyNameStore
    public var describeHost: @Sendable (Data) -> String
    public var fingerprint: @Sendable (Data) -> String
    public var openUpstream: @Sendable () async throws -> MessageChannel
    public var onDecision: @Sendable (SignContext, Decision) -> Void
    public var onUpstream: @Sendable (_ available: Bool) -> Void

    public init(queue: ApprovalQueue, keyNames: KeyNameStore,
                describeHost: @escaping @Sendable (Data) -> String,
                fingerprint: @escaping @Sendable (Data) -> String,
                openUpstream: @escaping @Sendable () async throws -> MessageChannel,
                onDecision: @escaping @Sendable (SignContext, Decision) -> Void,
                onUpstream: @escaping @Sendable (_ available: Bool) -> Void) {
        self.queue = queue
        self.keyNames = keyNames
        self.describeHost = describeHost
        self.fingerprint = fingerprint
        self.openUpstream = openUpstream
        self.onDecision = onDecision
        self.onUpstream = onUpstream
    }
}

/// Serves one client connection until it ends, then closes both channels.
public func runProxySession(client: MessageChannel, requester: Requester, env: ProxyEnvironment) async {
    await ProxySession(client: client, requester: requester, env: env).run()
}

private struct UpstreamClosed: Error {}

private final class ProxySession {
    private let client: MessageChannel
    private let requester: Requester
    private let env: ProxyEnvironment
    private var state = ConnectionState()
    private var upstream: MessageChannel?
    /// A client read started while a sign request was being decided.
    private var pendingRead: Task<AgentFrame?, Never>?

    init(client: MessageChannel, requester: Requester, env: ProxyEnvironment) {
        self.client = client
        self.requester = requester
        self.env = env
    }

    func run() async {
        defer {
            client.close()
            upstream?.close()
        }
        while let frame = await nextFrame() {
            let reply = await handle(frame)
            do { try await client.send(reply) } catch { break }
        }
    }

    /// The next client frame, or nil at client EOF or error.
    private func nextFrame() async -> AgentFrame? {
        if let read = pendingRead {
            pendingRead = nil
            return await read.value
        }
        return try? await client.receive()
    }

    private func handle(_ frame: AgentFrame) async -> AgentFrame {
        guard let request = try? parseRequest(frame) else { return .failure }
        switch request {
        case .requestIdentities:
            let reply = await forward(frame)
            if let identities = try? parseIdentitiesAnswer(reply) { env.keyNames.update(identities) }
            return reply
        case .sessionBind(let bind):
            return state.record(bind) ? await forward(frame) : .failure
        case .sign(let keyBlob, let data, _):
            guard let context = makeSignContext(keyBlob: keyBlob, data: data, state: state, requester: requester,
                                                keyNames: env.keyNames, describeHost: env.describeHost,
                                                fingerprint: env.fingerprint)
            else { return .failure }
            let decision = await decideWatchingClient(context)
            env.onDecision(context, decision)
            return decision == .denied ? .failure : await forward(frame)
        case .other:
            return .failure
        }
    }

    /// Decides `context` while reading the client's next frame. A client that goes away
    /// cancels the decision (which then denies); a frame that arrives first is kept for `nextFrame`.
    private func decideWatchingClient(_ context: SignContext) async -> Decision {
        let queue = env.queue
        let client = self.client
        let decider = Task { await queue.decide(context) }
        pendingRead = Task {
            let frame = try? await client.receive()
            if frame == nil { decider.cancel() }
            return frame
        }
        return await withTaskCancellationHandler {
            await decider.value
        } onCancel: {
            decider.cancel()
        }
    }

    /// Sends `frame` upstream and returns its reply, or `.failure` if the upstream is unusable.
    private func forward(_ frame: AgentFrame) async -> AgentFrame {
        do {
            let channel = try await openedUpstream()
            try await channel.send(frame)
            guard let reply = try await channel.receive() else { throw UpstreamClosed() }
            return reply
        } catch {
            upstream?.close()
            upstream = nil
            env.onUpstream(false)
            return .failure
        }
    }

    private func openedUpstream() async throws -> MessageChannel {
        if let upstream { return upstream }
        let channel = try await env.openUpstream()
        upstream = channel
        env.onUpstream(true)
        return channel
    }
}
