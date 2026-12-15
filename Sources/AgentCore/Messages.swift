import Foundation

public struct Identity: Equatable {
    public var keyBlob: Data
    public var comment: String

    public init(keyBlob: Data, comment: String) {
        self.keyBlob = keyBlob
        self.comment = comment
    }
}

public struct SessionBind: Equatable {
    public var hostKey: Data
    public var sessionID: Data
    public var signature: Data
    public var isForwarding: Bool

    public init(hostKey: Data, sessionID: Data, signature: Data, isForwarding: Bool) {
        self.hostKey = hostKey
        self.sessionID = sessionID
        self.signature = signature
        self.isForwarding = isForwarding
    }
}

public enum AgentRequest: Equatable {
    case requestIdentities
    case sign(keyBlob: Data, data: Data, flags: UInt32)
    case sessionBind(SessionBind)
    case other(type: UInt8)
}

private let sessionBindExtension = "session-bind@openssh.com"

public func parseRequest(_ frame: AgentFrame) throws -> AgentRequest {
    switch frame.type {
    case AgentMessageType.requestIdentities:
        return .requestIdentities
    case AgentMessageType.signRequest:
        var r = SSHReader(frame.payload)
        let keyBlob = try r.readString()
        let data = try r.readString()
        let flags = try r.readUInt32()
        return .sign(keyBlob: keyBlob, data: data, flags: flags)
    case AgentMessageType.extension_:
        var r = SSHReader(frame.payload)
        let name = String(decoding: try r.readString(), as: UTF8.self)
        guard name == sessionBindExtension else { return .other(type: frame.type) }
        let hostKey = try r.readString()
        let sessionID = try r.readString()
        let signature = try r.readString()
        let isForwarding = try r.readBool()
        return .sessionBind(SessionBind(hostKey: hostKey, sessionID: sessionID,
                                        signature: signature, isForwarding: isForwarding))
    default:
        return .other(type: frame.type)
    }
}

public func parseIdentitiesAnswer(_ frame: AgentFrame) throws -> [Identity] {
    guard frame.type == AgentMessageType.identitiesAnswer else { throw WireError.truncated }
    var r = SSHReader(frame.payload)
    let count = try r.readUInt32()
    var identities: [Identity] = []
    for _ in 0..<count {
        let blob = try r.readString()
        let comment = String(decoding: try r.readString(), as: UTF8.self)
        identities.append(Identity(keyBlob: blob, comment: comment))
    }
    return identities
}

public func sshsigNamespace(_ data: Data) -> String? {
    let magic = Data("SSHSIG".utf8)
    guard data.starts(with: magic) else { return nil }
    var r = SSHReader(Data(data.dropFirst(magic.count)))
    guard let ns = try? r.readString() else { return nil }
    return String(decoding: ns, as: UTF8.self)
}

public struct UserauthRequest: Equatable {
    public var sessionID: Data
    /// Present for `publickey-hostbound-v00@openssh.com`.
    public var hostKey: Data?

    public init(sessionID: Data, hostKey: Data?) {
        self.sessionID = sessionID
        self.hostKey = hostKey
    }
}

/// Reads `data` as a public key userauth request for `keyBlob` (RFC 4252 §7), with the checks
/// OpenSSH's agent makes; nil if it is not one.
public func parseUserauthRequest(_ data: Data, keyBlob: Data) -> UserauthRequest? {
    var r = SSHReader(data)
    do {
        let sessionID = try r.readString()
        guard !sessionID.isEmpty,
              try r.readByte() == 50, // SSH_MSG_USERAUTH_REQUEST
              (try? r.readString()) != nil, // user
              try r.readString() == Data("ssh-connection".utf8)
        else { return nil }
        let method = String(decoding: try r.readString(), as: UTF8.self)
        guard try r.readBool(),
              (try? r.readString()) != nil, // algorithm
              try r.readString() == keyBlob
        else { return nil }
        var hostKey: Data?
        switch method {
        case "publickey": break
        case "publickey-hostbound-v00@openssh.com": hostKey = try r.readString()
        default: return nil
        }
        return r.isAtEnd ? UserauthRequest(sessionID: sessionID, hostKey: hostKey) : nil
    } catch {
        return nil
    }
}
