import Foundation
import Security

/// Whether `signature` is a PKCS #1 v1.5 RSA signature over `data`, hashed with SHA-256 or SHA-512.
func isValidRSASignature(_ signature: Data, of data: Data, publicKeyDER: Data, sha512: Bool) -> Bool {
    let attributes: [CFString: Any] = [kSecAttrKeyType: kSecAttrKeyTypeRSA, kSecAttrKeyClass: kSecAttrKeyClassPublic]
    guard let key = SecKeyCreateWithData(publicKeyDER as CFData, attributes as CFDictionary, nil) else { return false }
    let algorithm: SecKeyAlgorithm = sha512 ? .rsaSignatureMessagePKCS1v15SHA512 : .rsaSignatureMessagePKCS1v15SHA256
    return SecKeyVerifySignature(key, algorithm, data as CFData, signature as CFData, nil)
}
