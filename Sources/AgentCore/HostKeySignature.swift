import Foundation
import Crypto
import _CryptoExtras

/// Whether `bind.signature` is its host key's signature over its session ID, the check OpenSSH's
/// agent makes. Handles Ed25519, ECDSA P-256/384/521, and RSA of 2048 bits or more with SHA-256 or
/// SHA-512. Anything else fails, host certificates and SHA-1 RSA included.
public func isValidSessionBind(_ bind: SessionBind) -> Bool {
    (try? verify(signature: bind.signature, of: bind.sessionID, hostKey: bind.hostKey)) ?? false
}

private struct Unsupported: Error {}

private func verify(signature: Data, of data: Data, hostKey: Data) throws -> Bool {
    var key = SSHReader(hostKey)
    var sigReader = SSHReader(signature)
    let keyType = String(decoding: try key.readString(), as: UTF8.self)
    let sigType = String(decoding: try sigReader.readString(), as: UTF8.self)
    let sig = try sigReader.readString()
    guard sigReader.isAtEnd else { return false }

    switch keyType {
    case "ssh-ed25519":
        let raw = try key.readString()
        guard key.isAtEnd, sigType == keyType else { return false }
        return try Curve25519.Signing.PublicKey(rawRepresentation: raw).isValidSignature(sig, for: data)

    case "ecdsa-sha2-nistp256", "ecdsa-sha2-nistp384", "ecdsa-sha2-nistp521":
        let curve = String(decoding: try key.readString(), as: UTF8.self)
        let point = try key.readString()
        guard key.isAtEnd, sigType == keyType, keyType == "ecdsa-sha2-" + curve else { return false }
        // Each curve hashes with its own SHA-2 size, as RFC 5656 requires.
        switch curve {
        case "nistp256":
            return try P256.Signing.PublicKey(x963Representation: point)
                .isValidSignature(.init(rawRepresentation: try ecdsaRaw(sig, width: 32)), for: data)
        case "nistp384":
            return try P384.Signing.PublicKey(x963Representation: point)
                .isValidSignature(.init(rawRepresentation: try ecdsaRaw(sig, width: 48)), for: data)
        default:
            return try P521.Signing.PublicKey(x963Representation: point)
                .isValidSignature(.init(rawRepresentation: try ecdsaRaw(sig, width: 66)), for: data)
        }

    case "ssh-rsa":
        let e = try magnitude(try key.readString())
        let n = try magnitude(try key.readString())
        guard key.isAtEnd, sig.count <= n.count else { return false }
        let publicKey = try _RSA.Signing.PublicKey(n: n, e: e)
        guard publicKey.keySizeInBits >= 2048 else { return false }
        // OpenSSH accepts a signature with its leading zero bytes dropped.
        let padded = _RSA.Signing.RSASignature(rawRepresentation: Data(count: n.count - sig.count) + sig)
        switch sigType {
        case "rsa-sha2-256":
            return publicKey.isValidSignature(padded, for: SHA256.hash(data: data), padding: .insecurePKCS1v1_5)
        case "rsa-sha2-512":
            return publicKey.isValidSignature(padded, for: SHA512.hash(data: data), padding: .insecurePKCS1v1_5)
        default:
            return false
        }

    default:
        return false
    }
}

/// An SSH ECDSA signature (mpint r, mpint s) as the fixed-width r ‖ s that CryptoKit takes.
private func ecdsaRaw(_ sig: Data, width: Int) throws -> Data {
    var r = SSHReader(sig)
    let parts = [try magnitude(try r.readString()), try magnitude(try r.readString())]
    guard r.isAtEnd, parts.allSatisfy({ $0.count <= width }) else { throw Unsupported() }
    return parts.reduce(Data()) { $0 + Data(count: width - $1.count) + $1 }
}

/// A non-negative SSH mpint as big-endian bytes without leading zeros.
private func magnitude(_ mpint: Data) throws -> Data {
    if let first = mpint.first, first & 0x80 != 0 { throw Unsupported() }
    return Data(mpint.drop { $0 == 0 })
}
