import Foundation

/// An OpenSSH certificate, as PROTOCOL.certkeys lays it out.
public struct Certificate {
    /// The plain public key blob the certificate certifies.
    public var publicKey: Data
    public var isHostCertificate: Bool
    public var principals: [String]
    /// Seconds since 1970; the certificate is valid from `validAfter` until before `validBefore`.
    public var validAfter: UInt64
    public var validBefore: UInt64
    public var hasCriticalOptions: Bool
    /// The CA's public key blob.
    public var signatureKey: Data
    public var signature: Data
    /// Everything the CA signed: the blob up to its signature.
    public var signedData: Data

    /// Nil if `blob` is not a well-formed certificate of a supported key type.
    public init?(_ blob: Data) {
        let suffix = "-cert-v01@openssh.com"
        var r = SSHReader(blob)
        guard let typeName = try? r.readString(),
              case let type = String(decoding: typeName, as: UTF8.self), type.hasSuffix(suffix)
        else { return nil }
        let plainType = String(type.dropLast(suffix.count))
        let keyFields: Int
        switch plainType {
        case "ssh-ed25519": keyFields = 1 // key
        case "ecdsa-sha2-nistp256", "ecdsa-sha2-nistp384", "ecdsa-sha2-nistp521": keyFields = 2 // curve, point
        case "ssh-rsa": keyFields = 2 // e, n
        default: return nil
        }
        do {
            _ = try r.readString() // nonce
            var key = SSHWriter()
            key.writeString(Data(plainType.utf8))
            for _ in 0..<keyFields { key.writeString(try r.readString()) }
            publicKey = key.data
            _ = try r.readUInt64() // serial
            isHostCertificate = try r.readUInt32() == 2 // SSH2_CERT_TYPE_HOST
            _ = try r.readString() // key id
            var names = SSHReader(try r.readString())
            principals = []
            while !names.isAtEnd { principals.append(String(decoding: try names.readString(), as: UTF8.self)) }
            validAfter = try r.readUInt64()
            validBefore = try r.readUInt64()
            hasCriticalOptions = !(try r.readString()).isEmpty
            _ = try r.readString() // extensions
            _ = try r.readString() // reserved
            signatureKey = try r.readString()
            signature = try r.readString()
            guard r.isAtEnd else { return nil }
            signedData = Data(blob.prefix(blob.count - 4 - signature.count))
        } catch {
            return nil
        }
    }

    /// The checks OpenSSH makes on a host certificate before it looks for a trusted CA:
    /// a host certificate, with principals, no critical options, valid at `now`, signed by its CA key.
    func isValidHostCertificate(at now: Date) -> Bool {
        let time = UInt64(max(0, now.timeIntervalSince1970))
        return isHostCertificate && !principals.isEmpty && !hasCriticalOptions
            && validAfter <= time && time < validBefore
            && isValidSignature(signature, of: signedData, by: signatureKey)
    }
}

/// The key a certificate certifies; nil if `blob` is not a certificate.
public func plainKey(fromCertificate blob: Data) -> Data? {
    Certificate(blob)?.publicKey
}
