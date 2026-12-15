import XCTest
@testable import AgentCore

func sessionBind(_ payload: Data) -> SessionBind {
    guard case .sessionBind(let bind)? = try? parseRequest(AgentFrame(type: AgentMessageType.extension_, payload: payload))
    else { fatalError("not a session-bind payload") }
    return bind
}

final class SessionBindVerifyTests: XCTestCase {
    let realBinds: [Data] = [Captured.ed25519Bind, Captured.ecdsa256Bind, Captured.ecdsa384Bind,
                             Captured.ecdsa521Bind, Captured.rsaSHA256Bind, Captured.rsaSHA512Bind,
                             Captured.forwardingBind, Captured.onwardBind]

    func testRealBindsOfEveryKeyTypeVerify() {
        for payload in realBinds { XCTAssertTrue(isValidSessionBind(sessionBind(payload))) }
    }

    func testChangedSessionIDFails() {
        for payload in realBinds {
            var bind = sessionBind(payload)
            bind.sessionID[bind.sessionID.startIndex] ^= 1
            XCTAssertFalse(isValidSessionBind(bind))
        }
    }

    func testSignatureFromAnotherSessionOfTheSameHostFails() {
        // Both sessions went to the same Ed25519 host key.
        var bind = sessionBind(Captured.ed25519Bind)
        bind.signature = sessionBind(Captured.forwardingBind).signature
        XCTAssertEqual(bind.hostKey, sessionBind(Captured.forwardingBind).hostKey)
        XCTAssertFalse(isValidSessionBind(bind))
    }

    func testSignatureOfAnotherKeyTypeFails() {
        var bind = sessionBind(Captured.ecdsa256Bind)
        bind.signature = sessionBind(Captured.ecdsa384Bind).signature
        XCTAssertFalse(isValidSessionBind(bind))
    }

    func testSHA1RSASignatureRefused() {
        var bind = sessionBind(Captured.rsaSHA256Bind)
        var r = SSHReader(bind.signature)
        _ = try! r.readString()
        var w = SSHWriter()
        w.writeString(Data("ssh-rsa".utf8))
        w.writeString(try! r.readString())
        bind.signature = w.data
        XCTAssertFalse(isValidSessionBind(bind))
    }

    func testMalformedBindsFail() {
        XCTAssertFalse(isValidSessionBind(SessionBind(hostKey: Data(), sessionID: Data(), signature: Data(),
                                                      isForwarding: false)))
        var bind = sessionBind(Captured.ed25519Bind)
        bind.signature.append(0)
        XCTAssertFalse(isValidSessionBind(bind))
    }

    func testParseHostboundUserauth() {
        let bind = sessionBind(Captured.ed25519Bind)
        let auth = parseUserauthRequest(Captured.ed25519Userauth, keyBlob: Captured.userKey)
        XCTAssertEqual(auth, UserauthRequest(sessionID: bind.sessionID, hostKey: bind.hostKey))
    }

    func testUserauthForAnotherKeyOrWithTrailingDataIsNotParsed() {
        XCTAssertNil(parseUserauthRequest(Captured.ed25519Userauth, keyBlob: Data([1])))
        XCTAssertNil(parseUserauthRequest(Captured.ed25519Userauth + Data([0]), keyBlob: Captured.userKey))
        XCTAssertNil(parseUserauthRequest(Data("plain".utf8), keyBlob: Captured.userKey))
    }
}
