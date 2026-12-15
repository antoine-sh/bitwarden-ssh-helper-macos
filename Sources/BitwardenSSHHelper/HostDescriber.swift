#if os(macOS)
import Foundation
import CryptoKit
import AgentCore

enum HostDescriber {
    /// The name `knownHostName` finds in `~/.ssh/known_hosts`, else the key's fingerprint
    /// (for a certificate, of the key it certifies, as `ssh-keygen -l` shows).
    static func describe(_ hostKey: Data) -> String {
        let file = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".ssh/known_hosts")
        let text = (try? String(contentsOf: file, encoding: .utf8)) ?? ""
        return knownHostName(for: hostKey, in: text) ?? fingerprint(plainKey(fromCertificate: hostKey) ?? hostKey)
    }

    /// Same format as `ssh-keygen -l`: `SHA256:` + unpadded base64 of the SHA-256 digest.
    static func fingerprint(_ blob: Data) -> String {
        var encoded = Data(SHA256.hash(data: blob)).base64EncodedString()
        while encoded.hasSuffix("=") { encoded.removeLast() }
        return "SHA256:" + encoded
    }
}
#endif
