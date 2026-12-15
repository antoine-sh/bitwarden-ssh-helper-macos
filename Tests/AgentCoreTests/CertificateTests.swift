import XCTest
@testable import AgentCore

final class CertificateTests: XCTestCase {
    let ed = sessionBind(Captured.ed25519CertBind).hostKey
    let p256 = sessionBind(Captured.ecdsa256CertBind).hostKey
    let rsa = sessionBind(Captured.rsaCertBind).hostKey
    let trusted = Captured.certAuthorities

    /// The CA line for the RSA host certificate's CA (P-384), with other host patterns.
    func rsaCALine(_ patterns: String) -> String {
        let line = trusted.split(separator: "\n").first { $0.contains("ecdsa-sha2-nistp384") }!
        return line.replacingOccurrences(of: "*.example.com", with: patterns)
    }

    func line(_ prefix: String, _ blob: Data) -> String {
        var r = SSHReader(blob)
        let type = String(decoding: try! r.readString(), as: UTF8.self)
        return "\(prefix) \(type) \(blob.base64EncodedString())"
    }

    func testCertificateBindsVerify() {
        for payload in [Captured.ed25519CertBind, Captured.ecdsa256CertBind, Captured.rsaCertBind] {
            XCTAssertTrue(isValidSessionBind(sessionBind(payload)))
            var bind = sessionBind(payload)
            bind.sessionID[bind.sessionID.startIndex] ^= 1
            XCTAssertFalse(isValidSessionBind(bind))
        }
    }

    func testCertificateBindMatchesItsUserauth() {
        var state = ConnectionState()
        XCTAssertTrue(state.record(sessionBind(Captured.rsaCertBind)))
        let c = makeSignContext(keyBlob: Captured.userKey, data: Captured.rsaCertUserauth, state: state,
                                requester: Requester(originatingApp: "a", chain: ["a"]), keyNames: KeyNameStore(),
                                describeHost: { knownHostName(for: $0, in: self.trusted) ?? "?" },
                                fingerprint: { _ in "fp" })
        XCTAssertEqual(c?.target, .host("rsa.example.com"))
    }

    func testPrincipalOfCertificateFromTrustedCA() {
        XCTAssertEqual(knownHostName(for: ed, in: trusted), "ed.example.com")
        XCTAssertEqual(knownHostName(for: p256, in: trusted), "p256.example.com") // RSA CA
        XCTAssertEqual(knownHostName(for: rsa, in: trusted), "rsa.example.com") // P-384 CA
    }

    func testPrincipalMustMatchTheCAPatterns() {
        XCTAssertEqual(knownHostName(for: rsa, in: rsaCALine("ALT.example.com")), "alt.example.com")
        XCTAssertEqual(knownHostName(for: rsa, in: rsaCALine("*.example.com,!rsa.example.com")), "alt.example.com")
        XCTAssertEqual(knownHostName(for: rsa, in: rsaCALine("[rsa.example.?om]:2222")), "rsa.example.com")
        XCTAssertNil(knownHostName(for: rsa, in: rsaCALine("*.other.com")))
    }

    func testUntrustedCAGivesNoName() {
        XCTAssertNil(knownHostName(for: rsa, in: ""))
        // Each CA is trusted for its own certificates only.
        let others = trusted.split(separator: "\n").filter { !$0.contains("ecdsa-sha2-nistp384") }.joined(separator: "\n")
        XCTAssertNil(knownHostName(for: rsa, in: others))
        // A plain line for a CA key does not make it a CA.
        XCTAssertNil(knownHostName(for: rsa, in: rsaCALine("*.example.com").replacingOccurrences(of: "@cert-authority ", with: "")))
    }

    func testChangedCertificateGivesNoName() {
        var forged = ed
        let range = forged.range(of: Data("ed.example.com".utf8))!
        forged[range.lowerBound + 1] = UInt8(ascii: "x")
        XCTAssertNil(knownHostName(for: forged, in: trusted))
    }

    func testCertificateNamedOnlyWhileValid() {
        let cert = Captured.ed25519CertJanuary2026
        let start = Date(timeIntervalSince1970: 1_767_225_600) // 2026-01-01T00:00:00Z
        let end = Date(timeIntervalSince1970: 1_769_904_000) // 2026-02-01T00:00:00Z
        XCTAssertNil(knownHostName(for: cert, in: trusted, now: start - 1))
        XCTAssertEqual(knownHostName(for: cert, in: trusted, now: start), "ed.example.com")
        XCTAssertEqual(knownHostName(for: cert, in: trusted, now: end - 1), "ed.example.com")
        XCTAssertNil(knownHostName(for: cert, in: trusted, now: end))
    }

    func testRevokedCAOrHostKeyGivesNoName() {
        let ca = String(rsaCALine("*").split(separator: " ").dropFirst(2).joined(separator: " "))
        XCTAssertNil(knownHostName(for: rsa, in: trusted + "\n@revoked * " + ca))
        let plain = plainKey(fromCertificate: rsa)!
        XCTAssertNil(knownHostName(for: rsa, in: trusted + "\n" + line("@revoked *", plain)))
        XCTAssertNil(knownHostName(for: plain, in: line("h.example.com", plain) + "\n" + line("@revoked *", plain)))
    }

    func testPlainLineForTheCertifiedKeyStillNamesIt() {
        let plain = plainKey(fromCertificate: ed)!
        XCTAssertEqual(knownHostName(for: ed, in: line("plain.example.com", plain)), "plain.example.com")
    }

    func testPlainKeyOfCertificate() throws {
        let plain = plainKey(fromCertificate: ed)!
        var r = SSHReader(plain)
        XCTAssertEqual(String(decoding: try r.readString(), as: UTF8.self), "ssh-ed25519")
        XCTAssertEqual(try r.readString().count, 32)
        XCTAssertTrue(r.isAtEnd)
        XCTAssertNil(plainKey(fromCertificate: plain))
    }
}
