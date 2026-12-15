import Foundation
import CryptoKit

/// Whether `bind.signature` is its host key's signature over its session ID, the check OpenSSH's
/// agent makes. For a host certificate, the key it certifies signs.
public func isValidSessionBind(_ bind: SessionBind) -> Bool {
    isValidSignature(bind.signature, of: bind.sessionID, by: plainKey(fromCertificate: bind.hostKey) ?? bind.hostKey)
}

/// Whether `signature` (SSH format) is `key`'s signature over `data`. Handles plain Ed25519,
/// ECDSA P-256/384/521, and RSA of 2048 bits or more with SHA-256 or SHA-512; anything else fails.
func isValidSignature(_ signature: Data, of data: Data, by key: Data) -> Bool {
    (try? verify(signature: signature, of: data, hostKey: key)) ?? false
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
        guard key.isAtEnd, n.count >= 256, sig.count <= n.count, // 2048 bits or more
              sigType == "rsa-sha2-256" || sigType == "rsa-sha2-512"
        else { return false }
        // OpenSSH accepts a signature with its leading zero bytes dropped.
        let padded = Data(count: n.count - sig.count) + sig
        return isValidRSASignature(padded, of: data, publicKeyDER: pkcs1PublicKeyDER(n: n, e: e),
                                   sha512: sigType == "rsa-sha2-512")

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

/// RSAPublicKey ::= SEQUENCE { modulus INTEGER, publicExponent INTEGER } (RFC 8017), in DER.
func pkcs1PublicKeyDER(n: Data, e: Data) -> Data {
    func length(_ count: Int) -> Data {
        if count < 0x80 { return Data([UInt8(count)]) }
        let bytes = withUnsafeBytes(of: count.bigEndian) { Data($0) }.drop { $0 == 0 }
        return Data([0x80 | UInt8(bytes.count)]) + bytes
    }
    func integer(_ magnitude: Data) -> Data {
        // A leading zero keeps the value positive (and encodes zero).
        let body = (magnitude.first ?? 0x80) & 0x80 != 0 ? Data([0]) + magnitude : magnitude
        return Data([0x02]) + length(body.count) + body
    }
    let content = integer(n) + integer(e)
    return Data([0x30]) + length(content.count) + content
}
