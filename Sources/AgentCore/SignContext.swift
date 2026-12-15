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

public struct ConnectionState {
    private var binds: [SessionBind] = []

    public init() {}

    public mutating func record(_ bind: SessionBind) { binds.append(bind) }

    public var isForwarded: Bool { binds.contains { $0.isForwarding } }
    public var originHostKey: Data? { binds.first { $0.isForwarding }?.hostKey }
    public var destinationHostKey: Data? { binds.last?.hostKey }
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

public func makeSignContext(keyBlob: Data, data: Data, state: ConnectionState, requester: Requester,
                            keyNames: KeyNameStore, describeHost: (Data) -> String,
                            fingerprint: (Data) -> String) -> SignContext {
    let target: Target
    if let ns = sshsigNamespace(data) {
        target = ns == "git" ? .gitSigning : .signature(namespace: ns)
    } else if let key = state.destinationHostKey {
        target = .host(describeHost(key))
    } else {
        target = .unknownHost
    }
    let origin = state.isForwarded ? state.originHostKey.map(describeHost) : nil
    return SignContext(keyBlob: keyBlob, keyLabel: keyNames.name(for: keyBlob) ?? fingerprint(keyBlob),
                       target: target, requester: requester, forwardedFrom: origin)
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
        return "approve a forwarded request from \(origin) to \(text) using '\(c.keyLabel)'"
    }
    let chain = c.requester.chain.joined(separator: " → ")
    switch c.target {
    case .host(let h): return "approve \(chain) using '\(c.keyLabel)' for \(h)"
    case .unknownHost: return "approve \(chain) using '\(c.keyLabel)' for an unknown host"
    case .gitSigning: return "approve \(chain) signing a git commit with '\(c.keyLabel)'"
    case .signature(let ns): return "approve \(chain) signing \"\(ns)\" data with '\(c.keyLabel)'"
    }
}
