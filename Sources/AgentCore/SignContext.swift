import Foundation

public enum Target: Hashable, Sendable {
    case host(String)
    case unknownHost
    case gitSigning
    case signature(namespace: String)
}

extension Target {
    public var label: String {
        switch self {
        case .host(let h): return h
        case .unknownHost: return "unknown host"
        case .gitSigning: return "git signing"
        case .signature(let ns): return "\(ns) signing"
        }
    }
}

/// The session-bind messages of one agent connection, checked as OpenSSH's agent checks them.
public struct ConnectionState {
    /// Binds whose signature verified and that broke no rule, oldest first.
    private var binds: [SessionBind] = []
    private var bindFailed = false
    private var sawForwarding = false
    private let verify: (SessionBind) -> Bool

    public init(verify: @escaping (SessionBind) -> Bool = isValidSessionBind) {
        self.verify = verify
    }

    /// Returns false when `bind` is refused: a bad signature, a session ID over 128 bytes or
    /// already bound to another key, a bind after one for authentication, or more than 16.
    @discardableResult
    public mutating func record(_ bind: SessionBind) -> Bool {
        // The flag is not signed, but claiming it only gets a client more prompts: always believe it.
        if bind.isForwarding { sawForwarding = true }
        let accepted = accept(bind)
        if !accepted { bindFailed = true }
        return accepted
    }

    private mutating func accept(_ bind: SessionBind) -> Bool {
        guard bind.sessionID.count <= 128, binds.allSatisfy(\.isForwarding), verify(bind) else { return false }
        if let known = binds.first(where: { $0.sessionID == bind.sessionID }) {
            return known.hostKey == bind.hostKey
        }
        guard binds.count < 16 else { return false }
        binds.append(bind)
        return true
    }

    public var isForwarded: Bool { sawForwarding }

    /// After a refused bind, the hops this connection reports can no longer be trusted.
    private var trustedBinds: [SessionBind] { bindFailed ? [] : binds }

    public var originHostKey: Data? {
        trustedBinds.first.flatMap { $0.isForwarding ? $0.hostKey : nil }
    }

    /// The host `data` would authenticate to, if a bind proves it. `.unknown` when nothing does;
    /// `.contradicted` when `data` is a userauth request for another session than the one bound.
    enum Destination { case host(Data), unknown, contradicted }

    func destination(of data: Data, keyBlob: Data) -> Destination {
        guard let auth = parseUserauthRequest(data, keyBlob: keyBlob), let last = trustedBinds.last else {
            return .unknown
        }
        // The remote end of a forwarded connection did not bind its own hop.
        if last.isForwarding { return .unknown }
        guard auth.sessionID == last.sessionID, auth.hostKey.map({ $0 == last.hostKey }) ?? true else {
            return .contradicted
        }
        return .host(last.hostKey)
    }
}

public final class KeyNameStore: @unchecked Sendable {
    private let lock = NSLock()
    private var names: [Data: String] = [:]

    public init() {}

    public func update(_ identities: [Identity]) {
        lock.lock(); defer { lock.unlock() }
        for id in identities where !id.comment.isEmpty { names[id.keyBlob] = id.comment }
    }

    public func name(for keyBlob: Data) -> String? {
        lock.lock(); defer { lock.unlock() }
        return names[keyBlob]
    }
}

public struct SignContext: Equatable, Sendable {
    public var keyBlob: Data
    public var keyLabel: String
    public var target: Target
    public var requester: Requester
    public var forwardedFrom: String?

    public init(keyBlob: Data, keyLabel: String, target: Target, requester: Requester, forwardedFrom: String?) {
        self.keyBlob = keyBlob
        self.keyLabel = keyLabel
        self.target = target
        self.requester = requester
        self.forwardedFrom = forwardedFrom
    }
}

/// `forwardedFrom` when the first bind of a forwarded connection did not verify.
public let unknownOrigin = "an unknown host"

/// Nil when the request contradicts the session bound on its connection: refuse it.
public func makeSignContext(keyBlob: Data, data: Data, state: ConnectionState, requester: Requester,
                            keyNames: KeyNameStore, describeHost: (Data) -> String,
                            fingerprint: (Data) -> String) -> SignContext? {
    let target: Target
    if let ns = sshsigNamespace(data) {
        target = ns == "git" ? .gitSigning : .signature(namespace: displaySafe(ns))
    } else {
        switch state.destination(of: data, keyBlob: keyBlob) {
        case .host(let key): target = .host(describeHost(key))
        case .unknown: target = .unknownHost
        case .contradicted: return nil
        }
    }
    let origin = state.isForwarded ? state.originHostKey.map(describeHost) ?? unknownOrigin : nil
    return SignContext(keyBlob: keyBlob, keyLabel: keyNames.name(for: keyBlob) ?? fingerprint(keyBlob),
                       target: target, requester: requester, forwardedFrom: origin)
}

/// The client chooses the namespace, so keep it from reshaping the prompt: only
/// letters, digits and `@._+-`, others become `?`, cut to 48 characters.
private func displaySafe(_ text: String) -> String {
    let allowed = Set("abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789@._+-")
    let cleaned = String(text.map { allowed.contains($0) ? $0 : "?" })
    return cleaned.count > 48 ? cleaned.prefix(48) + "…" : cleaned
}

public func promptReason(_ c: SignContext) -> String {
    if let origin = c.forwardedFrom {
        let text: String
        switch c.target {
        case .host(let h): text = h
        case .unknownHost: text = "an unknown host"
        case .gitSigning: text = "a git commit"
        case .signature(let ns): text = "\"\(ns)\" data"
        }
        // The destination comes from the remote host, so the prompt reports it as a claim.
        return "approve a forwarded request from \(origin), which says it is for \(text), using '\(c.keyLabel)'"
    }
    let chain = c.requester.chain.joined(separator: " → ")
    switch c.target {
    case .host(let h): return "approve \(chain) using '\(c.keyLabel)' for \(h)"
    case .unknownHost: return "approve \(chain) using '\(c.keyLabel)' for an unknown host"
    case .gitSigning: return "approve \(chain) signing a git commit with '\(c.keyLabel)'"
    case .signature(let ns): return "approve \(chain) signing \"\(ns)\" data with '\(c.keyLabel)'"
    }
}
